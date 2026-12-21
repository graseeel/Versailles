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
    /// Installed applications whose names sound like `name` without being it, the most probable first (the
    /// closest by pronunciation, then the best installed). The first one is opened when `name` matches no app
    /// for sure: the person decided that an installed app opens without confirmation.
    func similarApplications(to name: String) -> [FastPathApplication]
    /// Whether the name of another installed app goes on from `name` ("Safari Technology Preview" after
    /// "Safari"), which means the person may not have finished saying it. A copy installed loosely (a download,
    /// a build folder) does not count when `name` is installed properly: nobody means the copy by the short
    /// name. Nil when the resolver cannot tell, and the caller goes by the names it has.
    func isApplicationNameContinued(_ name: String) -> Bool?
}

public extension FastPathApplicationResolving {
    func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
    func similarApplications(to name: String) -> [FastPathApplication] { [] }
    func isApplicationNameContinued(_ name: String) -> Bool? { nil }
}
