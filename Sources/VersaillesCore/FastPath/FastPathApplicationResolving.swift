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
    /// Installed applications that answer to `name` equally well, with nothing to set one above the others
    /// ("System" for "System Settings" and "System Information"). Empty when one app (or none) answers. The
    /// person is asked which one is meant instead of the app being picked for them.
    func tiedApplications(for name: String) -> [FastPathApplication]
    /// The system's default web browser, for "abre o navegador"; nil when the platform does not say. "The browser"
    /// is the one the person chose for the system, not whichever browser a model thinks of first (L8, 21/12/2026:
    /// Safari opened while Ardia was the default).
    func defaultBrowser() -> FastPathApplication?
    /// The application the person chose for e-mail in the system, for "cria um e-mail" said elsewhere; nil when the platform
    /// does not say. Asked of the system alone: nothing of theirs is read.
    func defaultMailApplication() -> FastPathApplication?
    /// The home page of a site this Mac's browsers already know (their history) by `name`, a short spoken name
    /// written as normalized words ("x", "mercado livre"); nil when none does. Only for a name that is no
    /// installed app: "abre o X" opens the site the person visits, with no list of sites in the product.
    func knownSite(named name: String) -> URL?
    /// Waits, a moment at most, for the first reading of the browsers' history when it is still going on. True when it
    /// arrived meanwhile, and `knownSite` may answer now what it could not before; false at once in any other case.
    func firstKnownSitesArrived() async -> Bool
    /// Whether the app is running now; nil when the platform does not say. Closing an app that is not running
    /// must not open it.
    func isApplicationRunning(bundleID: String) -> Bool?
    /// The app in front, by its bundle identifier; nil when the platform does not say. For words that mean something only there:
    /// a tab in a browser, the page before in a browser or in the file manager.
    func frontBundleID() -> String?
    /// The installed application whose whole name (or spoken alias) is `name`, whatever the case and the accents:
    /// never a prefix, a part or a near miss. For finding names inside a sentence, where a tolerant match would turn
    /// common words into apps.
    func application(wholeNamed name: String) -> FastPathApplication?
}

public extension FastPathApplicationResolving {
    func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
    func similarApplications(to name: String) -> [FastPathApplication] { [] }
    func isApplicationNameContinued(_ name: String) -> Bool? { nil }
    func tiedApplications(for name: String) -> [FastPathApplication] { [] }
    func defaultBrowser() -> FastPathApplication? { nil }
    func defaultMailApplication() -> FastPathApplication? { nil }
    func knownSite(named name: String) -> URL? { nil }
    func firstKnownSitesArrived() async -> Bool { false }
    func isApplicationRunning(bundleID: String) -> Bool? { nil }
    func frontBundleID() -> String? { nil }
    func isBrowserInFront() -> Bool? { frontBundleID().map { KnownApplications.isBrowser($0) } }
    func application(wholeNamed name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
}

/// `base`, plus the system's default web browser and the sites its history knows, which only the platform can read.
public struct DefaultBrowserApplicationResolver: FastPathApplicationResolving {
    private let base: any FastPathApplicationResolving
    private let platformDefaultBrowser: @Sendable () -> FastPathApplication?
    private let platformKnownSite: (@Sendable (String) -> URL?)?
    private let platformSitesArrived: (@Sendable () async -> Bool)?
    private let platformIsRunning: (@Sendable (String) -> Bool?)?
    private let platformFront: (@Sendable () -> String?)?
    private let platformMail: (@Sendable () -> FastPathApplication?)?

    public init(
        base: any FastPathApplicationResolving,
        defaultBrowser: @escaping @Sendable () -> FastPathApplication?,
        knownSite: (@Sendable (String) -> URL?)? = nil,
        firstKnownSitesArrived: (@Sendable () async -> Bool)? = nil,
        isRunning: (@Sendable (String) -> Bool?)? = nil,
        frontBundleID: (@Sendable () -> String?)? = nil,
        defaultMail: (@Sendable () -> FastPathApplication?)? = nil
    ) {
        self.base = base
        self.platformDefaultBrowser = defaultBrowser
        self.platformKnownSite = knownSite
        self.platformSitesArrived = firstKnownSitesArrived
        self.platformIsRunning = isRunning
        self.platformFront = frontBundleID
        self.platformMail = defaultMail
    }

    public func defaultMailApplication() -> FastPathApplication? { asCataloged(platformMail?()) ?? base.defaultMailApplication() }

    public func frontBundleID() -> String? { platformFront?() ?? base.frontBundleID() }

    public func knownSite(named name: String) -> URL? {
        platformKnownSite?(name) ?? base.knownSite(named: name)
    }

    public func firstKnownSitesArrived() async -> Bool {
        guard let platformSitesArrived else { return await base.firstKnownSitesArrived() }
        return await platformSitesArrived()
    }

    public func isApplicationRunning(bundleID: String) -> Bool? {
        platformIsRunning?(bundleID) ?? base.isApplicationRunning(bundleID: bundleID)
    }

    public func defaultBrowser() -> FastPathApplication? { asCataloged(platformDefaultBrowser()) }

    /// An application the system named, as the catalog names it, so the step opens the same app the catalog would.
    private func asCataloged(_ application: FastPathApplication?) -> FastPathApplication? {
        guard let application else { return nil }
        if let known = base.resolveExactApplication(named: application.displayName), known.bundleID == application.bundleID {
            return known
        }
        return application
    }

    public func resolveApplication(named name: String) -> FastPathApplication? { base.resolveApplication(named: name) }
    public func resolveExactApplication(named name: String) -> FastPathApplication? {
        base.resolveExactApplication(named: name)
    }
    public func hasApplicationAlias(_ normalizedName: String) -> Bool { base.hasApplicationAlias(normalizedName) }
    public func similarApplications(to name: String) -> [FastPathApplication] { base.similarApplications(to: name) }
    public func isApplicationNameContinued(_ name: String) -> Bool? { base.isApplicationNameContinued(name) }
    public func tiedApplications(for name: String) -> [FastPathApplication] { base.tiedApplications(for: name) }
    public func application(wholeNamed name: String) -> FastPathApplication? { base.application(wholeNamed: name) }
}
