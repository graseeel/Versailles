import AVFoundation
import Foundation
import TestHostProtocol
import Testing

@Suite("Microphone permission (TestHost)")
struct MicrophonePermissionTests {
    @Test func microphoneStatusNames() {
        #expect(PermissionChecker.microphoneStatusName(for: .authorized) == "authorized")
        #expect(PermissionChecker.microphoneStatusName(for: .denied) == "denied")
        #expect(PermissionChecker.microphoneStatusName(for: .restricted) == "restricted")
        #expect(PermissionChecker.microphoneStatusName(for: .notDetermined) == "notDetermined")
    }

    @Test func infoPlistDeclaresMicrophoneUsageDescription() throws {
        // Tests/TestHostProtocolTests/<this file> -> package root is three levels up.
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let plistURL = packageRoot.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let plist = try #require(object as? [String: Any])
        let description = try #require(plist["NSMicrophoneUsageDescription"] as? String)
        #expect(!description.isEmpty)
        // The other usage descriptions must survive untouched.
        #expect(plist["NSScreenCaptureUsageDescription"] != nil)
        #expect(plist["NSAccessibilityUsageDescription"] != nil)
        #expect(plist["NSInputMonitoringUsageDescription"] != nil)
    }

    @Test func requestMicrophonePermissionUsesDedicatedKind() throws {
        let request = TestHostRequest(type: .requestMicrophonePermission)
        let data = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(TestHostRequest.self, from: data)
        #expect(decoded.type == .requestMicrophonePermission)
        #expect(String(data: data, encoding: .utf8)?.contains("request_microphone_permission") == true)
    }

    @Test func statusJSONCarriesMicrophoneAuthorizationStatus() throws {
        let status = TestHostStatus(
            version: "test",
            bundleIdentifier: "dev.versailles.testhost",
            executablePath: "/tmp/VersaillesTestHost",
            pid: 1,
            uid: 501,
            launchctlManagerName: "Aqua",
            guiSessionOnConsole: true,
            guiSessionLoginDone: true,
            axIsProcessTrusted: false,
            screenCaptureAccess: false,
            listenEventAccess: false,
            postEventAccess: false,
            microphoneAuthorizationStatus: "notDetermined",
            sessionListenOnlyTapCreated: false,
            activeJobCount: 0,
            queuedJobCount: 0,
            allowlistFilePath: "/tmp/allow.txt",
            repoRootPath: "/tmp/repo",
            timestampISO8601: "2026-12-19T00:00:00Z"
        )
        let data = try JSONEncoder().encode(status)
        #expect(String(data: data, encoding: .utf8)?.contains("\"microphoneAuthorizationStatus\":\"notDetermined\"") == true)
        let decoded = try JSONDecoder().decode(TestHostStatus.self, from: data)
        #expect(decoded.microphoneAuthorizationStatus == "notDetermined")
    }

    @Test func repoRootPrefersRemoteLayoutThenLocalLayoutThenRemoteDefault() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-testhost-paths-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let remote = home
            .appendingPathComponent("Developer", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)
        let local = home
            .appendingPathComponent("Developer", isDirectory: true)
            .appendingPathComponent("Projetos", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)

        // Neither layout exists: fall back to the remote path.
        #expect(TestHostPaths.resolvedRepoRootURL(homeDirectory: home) == remote)

        // Only the second layout exists: use it.
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        #expect(TestHostPaths.resolvedRepoRootURL(homeDirectory: home) == local)

        // Both exist: the remote layout wins, preserving remote behavior.
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        #expect(TestHostPaths.resolvedRepoRootURL(homeDirectory: home) == remote)
    }

    @Test func repoRootFromTheEnvironmentNeedsAnAbsolutePackageFolder() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-testhost-root-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let clone = home.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        let standard = TestHostPaths.resolvedRepoRootURL(homeDirectory: home)
        func resolved(_ value: String) -> URL {
            TestHostPaths.resolvedRepoRootURL(homeDirectory: home, environment: [TestHostPaths.repoRootEnvironmentKey: value])
        }

        // No Package.swift yet, an empty value, a relative path and "/" are all ignored.
        #expect(resolved(clone.path) == standard)
        #expect(resolved("") == standard)
        #expect(resolved("elsewhere") == standard)
        #expect(resolved("/") == standard)

        try Data().write(to: clone.appendingPathComponent("Package.swift"))
        #expect(resolved(clone.path).path == clone.path)
    }
}
