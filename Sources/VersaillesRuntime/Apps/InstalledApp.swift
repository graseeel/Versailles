import Foundation

/// Local metadata for one installed application. Icons are loaded on demand by the Mac adapter.
public struct InstalledApp: Hashable, Codable, Sendable {
    /// Name in the system language, as Finder shows it. This is the only name shown or spoken.
    public var displayName: String
    public var bundleID: String
    public var path: String
    /// Other names of the same app (for example the English name on a Portuguese system). They only
    /// widen name matching, so "open Calculator" still finds "Calculadora"; they are never displayed.
    public var alternateNames: [String]

    public init(displayName: String, bundleID: String, path: String, alternateNames: [String] = []) {
        self.displayName = displayName
        self.bundleID = bundleID
        self.path = path
        self.alternateNames = alternateNames
    }

    private enum CodingKeys: String, CodingKey {
        case displayName, bundleID, path, alternateNames
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try container.decode(String.self, forKey: .displayName)
        bundleID = try container.decode(String.self, forKey: .bundleID)
        path = try container.decode(String.self, forKey: .path)
        alternateNames = try container.decodeIfPresent([String].self, forKey: .alternateNames) ?? []
    }
}

public extension Collection where Element == InstalledApp {
    /// Canonical local ordering; no application list is ever sent to a model.
    func sortedForCatalog() -> [InstalledApp] {
        sorted { lhs, rhs in
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            if lhs.bundleID != rhs.bundleID { return lhs.bundleID < rhs.bundleID }
            return lhs.path < rhs.path
        }
    }
}
