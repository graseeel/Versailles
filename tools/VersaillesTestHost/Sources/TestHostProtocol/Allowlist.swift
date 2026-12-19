import Darwin
import Foundation

/// Outcome of validating a requested executable path against the TestHost allowlist.
public enum AllowlistDecision: Sendable, Equatable {
    case allowed(resolvedPath: String, rule: String)
    case denied(requestedPath: String, resolvedPath: String?, reason: String)
}

/// Validates child executables before execution.
/// Only canonical paths inside the synced repository root (`TestHostPaths.repoRootURL`) or explicitly listed in
/// `~/.config/versailles/testhost-allow.txt` are permitted.
public struct ExecutableAllowlist: Sendable {
    public let repoRootURL: URL
    public let allowlistFileURL: URL

    public init(
        repoRootURL: URL = TestHostPaths.repoRootURL,
        allowlistFileURL: URL = TestHostPaths.allowlistFileURL
    ) {
        self.repoRootURL = repoRootURL
        self.allowlistFileURL = allowlistFileURL
    }

    public func validate(executable: String, cwd: String?) -> AllowlistDecision {
        guard !executable.isEmpty, !executable.contains("\0") else {
            return .denied(requestedPath: executable, resolvedPath: nil, reason: "Empty or invalid executable path.")
        }

        let candidatePath: String
        if executable.hasPrefix("/") {
            candidatePath = executable
        } else if executable.hasPrefix("~/") {
            candidatePath = (executable as NSString).expandingTildeInPath
        } else if let cwd, !cwd.isEmpty {
            let expandedCWD = (cwd as NSString).expandingTildeInPath
            candidatePath = URL(fileURLWithPath: expandedCWD).appendingPathComponent(executable).path
        } else {
            return .denied(
                requestedPath: executable,
                resolvedPath: nil,
                reason: "Relative executable paths without cwd are not permitted."
            )
        }

        guard let resolved = Self.canonicalPath(candidatePath) else {
            return .denied(
                requestedPath: executable,
                resolvedPath: nil,
                reason: "Executable path does not exist or cannot be resolved."
            )
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir), !isDir.boolValue else {
            return .denied(
                requestedPath: executable,
                resolvedPath: resolved,
                reason: "Resolved path is not a regular file."
            )
        }
        guard FileManager.default.isExecutableFile(atPath: resolved) else {
            return .denied(
                requestedPath: executable,
                resolvedPath: resolved,
                reason: "Resolved file is not executable."
            )
        }

        if let repoResolved = Self.canonicalPath(repoRootURL.path) {
            let prefix = repoResolved.hasSuffix("/") ? repoResolved : repoResolved + "/"
            if resolved.hasPrefix(prefix) {
                return .allowed(resolvedPath: resolved, rule: "repo:\(prefix)")
            }
        }

        let extraEntries = loadAllowlistEntries()
        for entry in extraEntries {
            // Check trailing slash before expanding tilde because NSString.expandingTildeInPath strips it.
            let isDirectoryRule = entry.hasSuffix("/")
            var normalizedRulePath = entry
            if isDirectoryRule {
                while normalizedRulePath.count > 1 && normalizedRulePath.hasSuffix("/") {
                    normalizedRulePath.removeLast()
                }
            }
            let expanded = (normalizedRulePath as NSString).expandingTildeInPath

            guard let resolvedEntry = Self.canonicalPath(expanded) else {
                continue
            }

            // Refuse overly broad root rules ("/") even if present in the allowlist file.
            if isDirectoryRule && resolvedEntry == "/" {
                continue
            }

            if isDirectoryRule {
                let prefix = resolvedEntry.hasSuffix("/") ? resolvedEntry : resolvedEntry + "/"
                if resolved.hasPrefix(prefix) {
                    return .allowed(resolvedPath: resolved, rule: "allowlist-dir:\(prefix)")
                }
            } else if resolved == resolvedEntry {
                return .allowed(resolvedPath: resolved, rule: "allowlist:\(resolvedEntry)")
            }
        }

        return .denied(
            requestedPath: executable,
            resolvedPath: resolved,
            reason: "Path is outside \(repoRootURL.path) and not listed in \(allowlistFileURL.path)."
        )
    }

    private func loadAllowlistEntries() -> [String] {
        guard let content = try? String(contentsOf: allowlistFileURL, encoding: .utf8) else {
            return []
        }
        return content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    public static func canonicalPath(_ path: String) -> String? {
        guard let buffer = realpath(path, nil) else { return nil }
        defer { free(buffer) }
        return String(cString: buffer)
    }
}
