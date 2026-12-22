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

    /// Set by `install.sh` in the LaunchAgent, from the folder the script is in.
    public static let repoRootEnvironmentKey = "VERSAILLES_REPO_ROOT"

    public static var repoRootURL: URL {
        resolvedRepoRootURL(homeDirectory: homeDirectory, environment: ProcessInfo.processInfo.environment)
    }

    /// Repository root. The environment variable wins when it is an absolute path to a folder with a
    /// `Package.swift`. Without it: `~/Developer/Versailles`, then `~/Developer/Projetos/Versailles`,
    /// and the first one when neither exists.
    public static func resolvedRepoRootURL(homeDirectory: URL, environment: [String: String] = [:]) -> URL {
        if let path = environment[repoRootEnvironmentKey], path.hasPrefix("/"),
           FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("Package.swift").path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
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
