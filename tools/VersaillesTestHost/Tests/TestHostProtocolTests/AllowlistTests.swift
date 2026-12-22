import Foundation
import TestHostProtocol
import Testing

@Suite("ExecutableAllowlist")
struct AllowlistTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-allowlist-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeExecutable(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let script = Data("#!/bin/sh\nexit 0\n".utf8)
        try script.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test func directoryRuleWithTrailingSlashMatchesNestedFileAndSymlink() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("fake-repo", isDirectory: true)
        let buildRoot = root.appendingPathComponent("build-root", isDirectory: true)
        let siblingDir = root.appendingPathComponent("build-root-evil", isDirectory: true)
        let allowlistFile = root.appendingPathComponent("allow.txt")

        let realBinary = buildRoot
            .appendingPathComponent("sample/out/Products/Debug/VersaillesApp")
        let symlinkDir = buildRoot.appendingPathComponent("sample/debug")
        let symlinkBinary = symlinkDir.appendingPathComponent("VersaillesApp")
        let siblingBinary = siblingDir.appendingPathComponent("evil")

        try makeExecutable(at: realBinary)
        try makeExecutable(at: siblingBinary)
        try FileManager.default.createSymbolicLink(
            at: symlinkDir,
            withDestinationURL: buildRoot.appendingPathComponent("sample/out/Products/Debug", isDirectory: true)
        )

        let ruleLine = buildRoot.path + "/\n"
        try ruleLine.write(to: allowlistFile, atomically: true, encoding: .utf8)

        let allowlist = ExecutableAllowlist(repoRootURL: repoDir, allowlistFileURL: allowlistFile)

        // Direct nested path must match.
        let directDecision = allowlist.validate(executable: realBinary.path, cwd: nil)
        guard case let .allowed(directResolved, directRule) = directDecision else {
            Issue.record("Expected direct nested path to be allowed, got \(directDecision)")
            return
        }
        #expect(directResolved == ExecutableAllowlist.canonicalPath(realBinary.path))
        #expect(directRule.hasPrefix("allowlist-dir:"))

        // Path through symlink (debug -> out/Products/Debug) must also match after realpath resolution.
        let symlinkDecision = allowlist.validate(executable: symlinkBinary.path, cwd: nil)
        guard case let .allowed(symlinkResolved, symlinkRule) = symlinkDecision else {
            Issue.record("Expected symlinked path to be allowed, got \(symlinkDecision)")
            return
        }
        #expect(symlinkResolved == directResolved)
        #expect(symlinkRule.hasPrefix("allowlist-dir:"))

        // Sibling directory sharing the same prefix must be denied.
        let siblingDecision = allowlist.validate(executable: siblingBinary.path, cwd: nil)
        guard case .denied = siblingDecision else {
            Issue.record("Expected sibling prefix directory to be denied, got \(siblingDecision)")
            return
        }
    }

    @Test func symlinkEscapingAllowedDirectoryIsDenied() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("fake-repo", isDirectory: true)
        let allowedDir = root.appendingPathComponent("allowed", isDirectory: true)
        let outsideBinary = root.appendingPathComponent("outside/secret-tool")
        let escapeLink = allowedDir.appendingPathComponent("escape")
        let allowlistFile = root.appendingPathComponent("allow.txt")

        try FileManager.default.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try makeExecutable(at: outsideBinary)
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideBinary)
        try (allowedDir.path + "/\n").write(to: allowlistFile, atomically: true, encoding: .utf8)

        let allowlist = ExecutableAllowlist(repoRootURL: repoDir, allowlistFileURL: allowlistFile)
        let decision = allowlist.validate(executable: escapeLink.path, cwd: nil)
        guard case .denied = decision else {
            Issue.record("Expected escaping symlink to be denied, got \(decision)")
            return
        }
    }

    @Test func traversalRelativePrefixDirectoryNonExecutableAndRootRules() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("Versailles", isDirectory: true)
        let repoSibling = root.appendingPathComponent("Versailles-evil", isDirectory: true)
        let repoBin = repoDir.appendingPathComponent("bin/tool")
        let siblingBin = repoSibling.appendingPathComponent("tool")
        let outsideBin = root.appendingPathComponent("outside/tool")
        let nonExec = repoDir.appendingPathComponent("bin/readme.txt")
        let noSlashDir = root.appendingPathComponent("noslash", isDirectory: true)
        let noSlashBin = noSlashDir.appendingPathComponent("tool")
        let allowlistFile = root.appendingPathComponent("allow.txt")

        try makeExecutable(at: repoBin)
        try makeExecutable(at: siblingBin)
        try makeExecutable(at: outsideBin)
        try makeExecutable(at: noSlashBin)
        try Data("hello".utf8).write(to: nonExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        // Include directory rule without trailing slash and an overly broad root rule "/".
        try "\(noSlashDir.path)\n/\n".write(to: allowlistFile, atomically: true, encoding: .utf8)
        let allowlist = ExecutableAllowlist(repoRootURL: repoDir, allowlistFileURL: allowlistFile)

        // Internal ".." stays inside repo -> allowed.
        let internalDotDot = repoDir.appendingPathComponent("bin/../bin/tool").path
        guard case .allowed = allowlist.validate(executable: internalDotDot, cwd: nil) else {
            Issue.record("Expected internal .. path inside repo to be allowed")
            return
        }
        // Escaping ".." leaves repo -> denied.
        let escapingDotDot = repoDir.appendingPathComponent("../outside/tool").path
        guard case .denied = allowlist.validate(executable: escapingDotDot, cwd: nil) else {
            Issue.record("Expected escaping .. path to be denied")
            return
        }
        // Sibling sharing the repo prefix -> denied.
        guard case .denied = allowlist.validate(executable: siblingBin.path, cwd: nil) else {
            Issue.record("Expected sibling repo-prefix path to be denied")
            return
        }
        // Relative path without cwd -> denied; with cwd inside repo -> allowed.
        guard case .denied = allowlist.validate(executable: "bin/tool", cwd: nil) else {
            Issue.record("Expected relative path without cwd to be denied")
            return
        }
        guard case .allowed = allowlist.validate(executable: "bin/tool", cwd: repoDir.path) else {
            Issue.record("Expected relative path with repo cwd to be allowed")
            return
        }
        // Directory and non-executable file -> denied.
        guard case .denied = allowlist.validate(executable: repoDir.appendingPathComponent("bin").path, cwd: nil) else {
            Issue.record("Expected directory path to be denied")
            return
        }
        guard case .denied = allowlist.validate(executable: nonExec.path, cwd: nil) else {
            Issue.record("Expected non-executable file to be denied")
            return
        }
        // Directory rule without trailing slash fails closed.
        guard case .denied = allowlist.validate(executable: noSlashBin.path, cwd: nil) else {
            Issue.record("Expected directory rule without trailing slash to deny nested executable")
            return
        }
        // Root rule "/" must not allow arbitrary outside binaries.
        guard case .denied = allowlist.validate(executable: outsideBin.path, cwd: nil) else {
            Issue.record("Expected root '/' allowlist rule to be ignored")
            return
        }
    }
}
