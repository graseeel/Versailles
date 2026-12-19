import Foundation

/// Shared filesystem paths and identifiers for VersaillesTestHost.
public enum TestHostPaths {
    public static let bundleIdentifier = "dev.versailles.testhost"
    public static let version = "0.1.0"
    public static let launchAgentLabel = "dev.versailles.testhost"
    public static let defaultTimeoutSeconds: Double = 120.0
    public static let maxTimeoutSeconds: Double = 1800.0
    public static let maxRequestLineBytes = 4 * 1024 * 1024
    public static let streamChunkSize = 32 * 1024

    public static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    public static var applicationSupportDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)
    }

    public static var socketURL: URL {
        applicationSupportDirectory.appendingPathComponent("testhost.sock")
    }

    public static var repoRootURL: URL {
        resolvedRepoRootURL(homeDirectory: homeDirectory)
    }

    /// Repository root under a home directory. Remote machines sync to
    /// `~/Developer/Versailles`; Gabriel's own Mac syncs to
    /// `~/Developer/Projetos/Versailles`. Prefer the remote layout when
    /// both exist, and fall back to the remote layout when neither does.
    public static func resolvedRepoRootURL(homeDirectory: URL) -> URL {
        let developer = homeDirectory.appendingPathComponent("Developer", isDirectory: true)
        let remote = developer.appendingPathComponent("Versailles", isDirectory: true)
        if FileManager.default.fileExists(atPath: remote.path) {
            return remote
        }
        let local = developer
            .appendingPathComponent("Projetos", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return remote
    }

    public static var configDirectory: URL {
        homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("versailles", isDirectory: true)
    }

    public static var allowlistFileURL: URL {
        configDirectory.appendingPathComponent("testhost-allow.txt")
    }

    public static var logDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("VersaillesTestHost", isDirectory: true)
    }

    public static var logFileURL: URL {
        logDirectory.appendingPathComponent("testhost.log")
    }
}
