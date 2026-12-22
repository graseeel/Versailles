import AppKit
import Foundation
import VersaillesRuntime

/// A discovered application bundle before the portable catalog filtering rules.
public struct ApplicationBundleCandidate: Sendable {
    public var url: URL
    public var displayName: String
    public var alternateNames: [String]
    public var bundleID: String
    public var isNestedInApplication: Bool
    public var isBackgroundOnly: Bool
    public var isUIElement: Bool
    /// Whether the bundle declares an icon: a helper that only hosts services has none, and is not an app the
    /// person opens (`InstalledAppEligibility`).
    public var declaresIcon: Bool
    /// Whether the missing icon counts against the bundle: only for system folders (`InstalledAppEligibility.iconRequiredRoots`).
    public var iconRequired: Bool
    public var sourceRank: Int

    public init(
        url: URL,
        displayName: String,
        alternateNames: [String] = [],
        bundleID: String,
        isNestedInApplication: Bool,
        isBackgroundOnly: Bool,
        isUIElement: Bool,
        declaresIcon: Bool = true,
        iconRequired: Bool = false,
        sourceRank: Int
    ) {
        self.url = url
        self.displayName = displayName
        self.alternateNames = alternateNames
        self.bundleID = bundleID
        self.isNestedInApplication = isNestedInApplication
        self.isBackgroundOnly = isBackgroundOnly
        self.isUIElement = isUIElement
        self.declaresIcon = declaresIcon
        self.iconRequired = iconRequired
        self.sourceRank = sourceRank
    }
}

/// Pure filtering and duplicate selection for discovered application bundles.
public enum InstalledApplicationFilter: Sendable {
    public static func filter(_ candidates: [ApplicationBundleCandidate]) -> [InstalledApp] {
        let eligible = candidates.filter { candidate in
            candidate.url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
                && !candidate.isNestedInApplication
                // An app in the Trash was removed by the person: it is not one they can mean.
                && !candidate.url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" })
                && !candidate.isBackgroundOnly
                && !candidate.isUIElement
                && (candidate.declaresIcon || !candidate.iconRequired)
                && !candidate.bundleID.isEmpty
                && !candidate.displayName.isEmpty
        }

        var selected: [String: ApplicationBundleCandidate] = [:]
        for candidate in eligible {
            guard let current = selected[candidate.bundleID] else {
                selected[candidate.bundleID] = candidate
                continue
            }
            if candidate.preference(over: current) {
                selected[candidate.bundleID] = candidate
            }
        }

        return selected.values.map {
            InstalledApp(displayName: $0.displayName, bundleID: $0.bundleID, path: $0.url.path, alternateNames: $0.alternateNames)
        }.sortedForCatalog()
    }
}

private extension ApplicationBundleCandidate {
    func preference(over other: ApplicationBundleCandidate) -> Bool {
        if sourceRank != other.sourceRank { return sourceRank < other.sourceRank }
        let standardizedPath = url.standardizedFileURL.path
        let otherPath = other.url.standardizedFileURL.path
        return standardizedPath < otherPath
    }
}

/// Scans application folders off the calling thread and merges Spotlight results.
public struct InstalledApplicationScanner: Sendable {
    /// Folders where a bundle without an icon is dropped as a system helper; injectable so tests need not touch /System.
    private let iconRequiredRoots: [String]

    public init(iconRequiredRoots: [String] = InstalledAppEligibility.iconRequiredRoots) {
        self.iconRequiredRoots = iconRequiredRoots
    }

    public static var defaultRoots: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    /// Folder and Spotlight I/O runs in a detached utility task, never on MainActor.
    public func scanFolders(roots: [URL], spotlightApps: [URL]) async throws -> [InstalledApp] {
        InstalledApplicationFilter.filter(try await scanCandidates(roots: roots, spotlightApps: spotlightApps))
    }

    func scanCandidates(roots: [URL], spotlightApps: [URL]) async throws -> [ApplicationBundleCandidate] {
        let cancelled = MacLockedState(false)
        let iconRoots = iconRequiredRoots
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) { () throws -> [ApplicationBundleCandidate] in
                let fileManager = FileManager()
                var candidates: [ApplicationBundleCandidate] = []
                for (rank, root) in roots.enumerated() {
                    try Self.checkCancellation(cancelled)
                    candidates.append(contentsOf: try Self.candidates(in: root, sourceRank: rank, fileManager: fileManager, iconRoots: iconRoots, cancelled: cancelled))
                }
                let folderRank = roots.count
                for url in spotlightApps {
                    try Self.checkCancellation(cancelled)
                    if let candidate = Self.candidate(at: url, sourceRank: folderRank, fileManager: fileManager, iconRoots: iconRoots) {
                        candidates.append(candidate)
                    }
                }
                return candidates
            }.value
        } onCancel: {
            cancelled.withValue { $0 = true }
        }
    }

    private static func checkCancellation(_ cancelled: MacLockedState<Bool>) throws {
        if Task.isCancelled || cancelled.read({ $0 }) {
            throw CancellationError()
        }
    }

    private static func candidates(
        in root: URL,
        sourceRank: Int,
        fileManager: FileManager,
        iconRoots: [String],
        cancelled: MacLockedState<Bool>
    ) throws -> [ApplicationBundleCandidate] {
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return try children.compactMap { url in
            try checkCancellation(cancelled)
            return candidate(at: url, sourceRank: sourceRank, fileManager: fileManager, iconRoots: iconRoots)
        }
    }

    /// Reads a single application bundle off the calling thread's actor policy.
    func candidate(at url: URL, sourceRank: Int) -> ApplicationBundleCandidate? {
        Self.candidate(at: url, sourceRank: sourceRank, fileManager: FileManager(), iconRoots: iconRequiredRoots)
    }

    private static func candidate(at url: URL, sourceRank: Int, fileManager: FileManager, iconRoots: [String]) -> ApplicationBundleCandidate? {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }
        let contents = standardized.appendingPathComponent("Contents", isDirectory: true)
        let plistURL = contents.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        guard InstalledAppEligibility.isApplicationPackageType(plist["CFBundlePackageType"]) else { return nil }
        guard let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }

        let names = ApplicationDisplayName.resolve(bundleURL: standardized, infoPlist: plist)

        return ApplicationBundleCandidate(
            url: standardized,
            displayName: names.display,
            alternateNames: names.alternates,
            bundleID: bundleID,
            isNestedInApplication: isNestedInApplication(standardized),
            isBackgroundOnly: InstalledAppEligibility.isOn(plist["LSBackgroundOnly"]),
            isUIElement: InstalledAppEligibility.isOn(plist["LSUIElement"]),
            declaresIcon: InstalledAppEligibility.declaresIcon(plist),
            iconRequired: InstalledAppEligibility.requiresIcon(atPath: standardized.path, roots: iconRoots),
            sourceRank: sourceRank
        )
    }

    private static func isNestedInApplication(_ url: URL) -> Bool {
        var ancestor = url.deletingLastPathComponent()
        while ancestor.path != "/" && ancestor.path != ancestor.deletingLastPathComponent().path {
            if ancestor.pathExtension.caseInsensitiveCompare("app") == .orderedSame { return true }
            ancestor = ancestor.deletingLastPathComponent()
        }
        return ancestor.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }
}

/// Loads and caches icons independently from the application metadata list.
///
/// The cache is bounded by both item count and estimated memory cost, and is cleared
/// immediately when macOS reports warning or critical memory pressure.
@MainActor
public final class InstalledApplicationIconLoader {
    /// Upper bound on cached icon entries.
    public static let cacheCountLimit = 64
    /// Upper bound on total estimated memory cost (in bytes) of cached icons.
    public static let cacheTotalCostLimit = 8 * 1024 * 1024

    private let cache = NSCache<NSString, NSImage>()
    private let iconProvider: (String) -> NSImage?
    private let costEstimator: @MainActor (NSImage) -> Int
    private var memoryPressureObserver: MemoryPressureObserver?

    public convenience init() {
        self.init(
            countLimit: Self.cacheCountLimit,
            totalCostLimit: Self.cacheTotalCostLimit,
            iconProvider: { NSWorkspace.shared.icon(forFile: $0) },
            costEstimator: Self.estimatedCost(of:),
            observeMemoryPressure: true
        )
    }

    init(
        countLimit: Int = InstalledApplicationIconLoader.cacheCountLimit,
        totalCostLimit: Int = InstalledApplicationIconLoader.cacheTotalCostLimit,
        iconProvider: @escaping (String) -> NSImage?,
        costEstimator: @escaping @MainActor (NSImage) -> Int = InstalledApplicationIconLoader.estimatedCost(of:),
        observeMemoryPressure: Bool = false
    ) {
        self.iconProvider = iconProvider
        self.costEstimator = costEstimator
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit

        if observeMemoryPressure {
            memoryPressureObserver = MemoryPressureObserver { [weak self] in
                self?.handleMemoryPressure()
            }
        } else {
            memoryPressureObserver = nil
        }
    }

    public func icon(for app: InstalledApp) -> NSImage? {
        let key = app.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let icon = iconProvider(app.path) else { return nil }
        let cost = max(1, costEstimator(icon))
        cache.setObject(icon, forKey: key, cost: cost)
        return icon
    }

    public func cachedIcon(for app: InstalledApp) -> NSImage? {
        cache.object(forKey: app.path as NSString)
    }

    public func removeIcon(for app: InstalledApp) {
        cache.removeObject(forKey: app.path as NSString)
    }

    /// Removes all cached icons immediately.
    public func removeAllIcons() {
        cache.removeAllObjects()
    }

    func handleMemoryPressure() {
        removeAllIcons()
    }

    var countLimit: Int { cache.countLimit }
    var totalCostLimit: Int { cache.totalCostLimit }

    /// Estimates memory cost in bytes without inflating lazy IconServices representations.
    ///
    /// `NSWorkspace.shared.icon(forFile:)` returns lazy `NSISIconImageRep` entries up to 2048x2048
    /// that do not allocate backing bitmaps up front. Only rasterized `NSBitmapImageRep` entries
    /// are summed directly; otherwise we fall back to the image's logical point area.
    static func estimatedCost(of image: NSImage) -> Int {
        var bitmapBytes = 0
        for rep in image.representations {
            guard let bitmap = rep as? NSBitmapImageRep else { continue }
            let rowBytes = bitmap.bytesPerRow > 0
                ? bitmap.bytesPerRow
                : max(0, bitmap.pixelsWide) * max(bitmap.bitsPerPixel / 8, 4)
            bitmapBytes += max(0, rowBytes * max(0, bitmap.pixelsHigh))
        }
        if bitmapBytes > 0 { return bitmapBytes }
        let width = max(1.0, ceil(image.size.width))
        let height = max(1.0, ceil(image.size.height))
        return max(1, Int(width * height) * 4)
    }
}

/// Cancels its kernel memory-pressure dispatch source on deinit with zero idle CPU cost.
private final class MemoryPressureObserver: @unchecked Sendable {
    private let source: any DispatchSourceMemoryPressure

    init(onPressure: @escaping @MainActor () -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        self.source = source
        source.setEventHandler { [weak source] in
            guard let source, !source.isCancelled else { return }
            let data = source.data
            guard data.contains(.warning) || data.contains(.critical) else { return }
            MainActor.assumeIsolated {
                onPressure()
            }
        }
        source.activate()
    }

    deinit {
        source.cancel()
    }
}
