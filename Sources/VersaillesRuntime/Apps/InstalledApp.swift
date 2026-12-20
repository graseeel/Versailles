import Foundation

/// Local metadata for one installed application. Icons are loaded on demand by the Mac adapter.
public struct InstalledApp: Hashable, Codable, Sendable {
    public var displayName: String
    public var bundleID: String
    public var path: String

    public init(displayName: String, bundleID: String, path: String) {
        self.displayName = displayName
        self.bundleID = bundleID
        self.path = path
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
