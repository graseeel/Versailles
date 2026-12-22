import Foundation
import VersaillesCore

/// Synchronous local application resolution for routing and execution adapters.
public protocol InstalledAppResolving: FastPathApplicationResolving {
    func resolve(command: String) -> InstalledApp?
    func resolve(name: String) -> InstalledApp?
    func resolveExact(name: String) -> InstalledApp?
    func hasApplicationAlias(_ normalizedName: String) -> Bool
}

public extension InstalledAppResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        resolve(name: name).map(Self.application)
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        resolveExact(name: name).map(Self.application)
    }

    private static func application(_ app: InstalledApp) -> FastPathApplication {
        FastPathApplication(displayName: app.displayName, bundleID: app.bundleID)
    }
}

/// Resolves a spoken/typed application name without sending the catalog to a model.
public struct InstalledAppResolver: InstalledAppResolving {
    private let matcher: AppNameMatcher

    public init(apps: [InstalledApp], aliases: [String: String] = AppNameMatcher.defaultAliases) {
        matcher = AppNameMatcher(apps: apps, aliases: aliases)
    }

    public init(matcher: AppNameMatcher) {
        self.matcher = matcher
    }

    public func resolve(name: String) -> InstalledApp? {
        matcher.match(name)
    }

    public func resolveExact(name: String) -> InstalledApp? {
        matcher.matchExact(name)
    }

    public func hasApplicationAlias(_ normalizedName: String) -> Bool {
        matcher.hasAlias(normalizedName)
    }

    public func application(wholeNamed name: String) -> FastPathApplication? {
        matcher.matchWhole(name).map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID) }
    }

    public func isApplicationNameContinued(_ name: String) -> Bool? {
        matcher.isNameContinued(name)
    }

    public func tiedApplications(for name: String) -> [FastPathApplication] {
        matcher.tiedApps(for: name).map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID) }
    }

    public func similarApplications(to name: String) -> [FastPathApplication] {
        matcher.similarApps(to: name).map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID) }
    }

    public func resolve(command: String) -> InstalledApp? {
        var words = Self.normalize(command).split(separator: " ").map(String.init)
        if words.first == "versailles" { words.removeFirst() }
        stripLeadIns(&words)
        guard let verb = words.first else { return nil }

        let isOpen = ["abre", "abra", "abrir", "open"].contains(verb)
        let isGo = ["vai", "go"].contains(verb)
        guard isOpen || isGo else { return nil }
        words.removeFirst()

        if isGo, let first = words.first, ["para", "to", "for"].contains(first) {
            words.removeFirst()
        }
        stripLeadingArticle(&words)
        stripPolitenessTail(&words)
        guard !words.isEmpty else { return nil }
        return matcher.match(words.joined(separator: " "))
    }

    private func stripLeadIns(_ words: inout [String]) {
        while !words.isEmpty {
            if words.starts(with: ["por", "favor"]) || words.starts(with: ["voce", "consegue"])
                || words.starts(with: ["can", "you"]) {
                words.removeFirst(2)
            } else if let first = words.first, ["pode", "consegue", "please"].contains(first) {
                words.removeFirst()
            } else {
                break
            }
        }
    }

    private func stripLeadingArticle(_ words: inout [String]) {
        guard let first = words.first, ["o", "a", "os", "as", "um", "uma", "the", "an"].contains(first) else {
            return
        }
        words.removeFirst()
    }

    private func stripPolitenessTail(_ words: inout [String]) {
        if words.suffix(2) == ["por", "favor"] {
            words.removeLast(2)
        } else if words.last == "please" {
            words.removeLast()
        }
    }

    private static func normalize(_ text: String) -> String {
        AppNameMatcher.normalize(text)
    }
}
