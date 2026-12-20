import Foundation

/// The single locally selected application; no catalog crosses this boundary.
public struct FastPathApplication: Hashable, Sendable {
    public var displayName: String
    public var bundleID: String

    public init(displayName: String, bundleID: String) {
        self.displayName = displayName
        self.bundleID = bundleID
    }
}

/// Local application-name resolution injected into the FastPath by a higher-level target.
public protocol FastPathApplicationResolving: Sendable {
    func resolveApplication(named name: String) -> FastPathApplication?
    func resolveExactApplication(named name: String) -> FastPathApplication?
    func hasApplicationAlias(_ normalizedName: String) -> Bool
}

public extension FastPathApplicationResolving {
    func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
}
