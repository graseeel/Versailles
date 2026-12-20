import AppKit
import Foundation
import VersaillesRuntime

/// A discovered application bundle before the portable catalog filtering rules.
public struct ApplicationBundleCandidate: Sendable {
    public var url: URL
    public var displayName: String
    public var bundleID: String
    public var isNestedInApplication: Bool
    public var isBackgroundOnly: Bool
    public var isUIElement: Bool
    public var sourceRank: Int

    public init(
        url: URL,
        displayName: String,
        bundleID: String,
        isNestedInApplication: Bool,
        isBackgroundOnly: Bool,
        isUIElement: Bool,
        sourceRank: Int
    ) {
        self.url = url
        self.displayName = displayName
        self.bundleID = bundleID
        self.isNestedInApplication = isNestedInApplication
        self.isBackgroundOnly = isBackgroundOnly
        self.isUIElement = isUIElement
        self.sourceRank = sourceRank
    }
}

/// Pure filtering and duplicate selection for discovered application bundles.
public enum InstalledApplicationFilter: Sendable {
    public static func filter(_ candidates: [ApplicationBundleCandidate]) -> [InstalledApp] {
        let eligible = candidates.filter { candidate in
            candidate.url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
                && !candidate.isNestedInApplication
                && !candidate.isBackgroundOnly
                && !candidate.isUIElement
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
            InstalledApp(displayName: $0.displayName, bundleID: $0.bundleID, path: $0.url.path)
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
    public init() {}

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
        let cancelled = MacLockedState(false)
        let candidates = try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) { () throws -> [ApplicationBundleCandidate] in
                let fileManager = FileManager()
                var candidates: [ApplicationBundleCandidate] = []
                for (rank, root) in roots.enumerated() {
                    try Self.checkCancellation(cancelled)
                    candidates.append(contentsOf: try Self.candidates(in: root, sourceRank: rank, fileManager: fileManager, cancelled: cancelled))
                }
                let folderRank = roots.count
                for url in spotlightApps {
                    try Self.checkCancellation(cancelled)
                    if let candidate = Self.candidate(at: url, sourceRank: folderRank, fileManager: fileManager) {
                        candidates.append(candidate)
                    }
                }
                return candidates
            }.value
        } onCancel: {
            cancelled.withValue { $0 = true }
        }
        return InstalledApplicationFilter.filter(candidates)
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
            return candidate(at: url, sourceRank: sourceRank, fileManager: fileManager)
        }
    }

    private static func candidate(at url: URL, sourceRank: Int, fileManager: FileManager) -> ApplicationBundleCandidate? {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }
        let contents = standardized.appendingPathComponent("Contents", isDirectory: true)
        let plistURL = contents.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        if let packageType = plist["CFBundlePackageType"] as? String, packageType != "APPL" { return nil }
        guard let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }

        let bundle = Bundle(url: standardized)
        let localized = bundle?.localizedInfoDictionary
        let displayName = (localized?["CFBundleDisplayName"] as? String)
            ?? (localized?["CFBundleName"] as? String)
            ?? (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? standardized.deletingPathExtension().lastPathComponent

        return ApplicationBundleCandidate(
            url: standardized,
            displayName: displayName,
            bundleID: bundleID,
            isNestedInApplication: isNestedInApplication(standardized),
            isBackgroundOnly: plist["LSBackgroundOnly"] as? Bool ?? false,
            isUIElement: plist["LSUIElement"] as? Bool ?? false,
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
@MainActor
public final class InstalledApplicationIconLoader {
    private var cache: [String: NSImage] = [:]

    public init() {}

    public func icon(for app: InstalledApp) -> NSImage? {
        if let cached = cache[app.path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        cache[app.path] = icon
        return icon
    }

    public func cachedIcon(for app: InstalledApp) -> NSImage? {
        cache[app.path]
    }

    public func removeIcon(for app: InstalledApp) {
        cache.removeValue(forKey: app.path)
    }
}
