import Foundation
import Security
import VersaillesCore

/// Moves the saved keys from the installed build to a new build at install time, without the
/// keychain password and without a dialog.
///
/// Why: a build signed without a Team ID owns its login-keychain items by cdhash. A new build of the
/// same app (same designated requirement) cannot read them, delete them or safely update them; only
/// the build that saved them can. So `scripts/package-app.sh --install` runs, before replacing the
/// app, `<new> --keychain-handoff-import <installed executable>`:
///
/// 1. The new build checks that the installed executable satisfies its own designated requirement
///    (same identifier and certificate) and that it knows the hand-off (`marker`).
/// 2. It starts the installed build with `--keychain-handoff-export`. The installed build checks that
///    its parent process satisfies *its* designated requirement, then writes the keys it can read to
///    the pipe (never to disk or to the terminal).
/// 3. The new build saves its own copies and reads each one back. Only then it asks the installed
///    build to delete the copies the new build cannot read; anything else is kept.
///
/// Output on the terminal holds reference names and counts only.
public enum KeychainHandoff {
    static let exportFlag = "--keychain-handoff-export"
    static let importFlag = "--keychain-handoff-import"
    static let serviceFlag = "--service"
    /// Present in every build that can export; the importer looks for it before running an old build,
    /// so a build without the hand-off is never started (it would open the whole app).
    static let marker = "dev.versailles.keychain-handoff.v1"
    static let defaultService = "dev.versailles.secrets"
    static let testServicePrefix = "dev.versailles.tests."
    static let exportTimeout: TimeInterval = 20

    public enum ExitCode: Int32 {
        case success = 0
        case usage = 64
        case notSupportedByInstalledBuild = 65
        case identityMismatch = 66
        case exportFailed = 67
        case importFailed = 68
    }

    /// Runs the hand-off when the arguments ask for it and returns the process exit code;
    /// `nil` for a normal launch. Call before the app starts.
    public static func runIfRequested(arguments: [String]) -> Int32? {
        let arguments = Array(arguments.dropFirst())
        guard let mode = arguments.first, mode == exportFlag || mode == importFlag else { return nil }
        var service = defaultService
        var positional: [String] = []
        var index = 1
        while index < arguments.count {
            if arguments[index] == serviceFlag, index + 1 < arguments.count {
                service = arguments[index + 1]
                index += 2
            } else {
                positional.append(arguments[index])
                index += 1
            }
        }
        guard isAllowedService(service) else {
            report("keychain hand-off: service not allowed")
            return ExitCode.usage.rawValue
        }
        if mode == exportFlag {
            return export(service: service).rawValue
        }
        guard positional.count == 1 else {
            report("usage: \(importFlag) <installed executable> [\(serviceFlag) <service>]")
            return ExitCode.usage.rawValue
        }
        return importKeys(from: positional[0], service: service).rawValue
    }

    static func isAllowedService(_ service: String) -> Bool {
        service == defaultService || (service.hasPrefix(testServicePrefix) && service.count > testServicePrefix.count)
    }

    // MARK: - Wire format

    struct Payload: Codable, Equatable {
        struct Item: Codable, Equatable {
            var ref: String
            var account: String
            var value: String
        }
        var marker: String
        var items: [Item]
    }

    struct DeleteRequest: Codable, Equatable {
        var delete: [String]
    }

    /// The accounts the installed build may delete: those the new build cannot read itself.
    static func accountsToDelete(exported: [Payload.Item], readableByNewBuild: (String) -> Bool) -> [String] {
        exported.map(\.account).filter { !readableByNewBuild($0) }
    }

    // MARK: - Export (installed build)

    static func export(service: String) -> ExitCode {
        guard let own = ownDesignatedRequirement(),
              own.isCertificateBased || service.hasPrefix(testServicePrefix),
              parentSatisfies(own.requirement) else {
            report("keychain hand-off: the requesting process is not this app")
            return .identityMismatch
        }
        let items = LegacyKeychainItems(service: service)
        let readable: [LegacyKeychainItems.ReadableItem]
        do {
            readable = try LegacyUserInteraction.disabled { try items.readableItems() }
        } catch {
            report("keychain hand-off: could not list the saved keys")
            return .exportFailed
        }
        let payload = Payload(marker: marker, items: readable.map {
            Payload.Item(ref: $0.ref.name, account: $0.account, value: $0.secret.reveal())
        })
        guard var line = try? JSONEncoder().encode(payload) else { return .exportFailed }
        line.append(0x0A)
        FileHandle.standardOutput.write(line)

        // Wait for the importer's verdict. Anything but a valid delete request keeps every copy.
        guard let answer = Swift.readLine(strippingNewline: true),
              let request = try? JSONDecoder().decode(DeleteRequest.self, from: Data(answer.utf8)) else {
            return .success
        }
        let exported = Set(readable.map(\.account))
        let deleted = LegacyUserInteraction.disabled {
            items.delete(accounts: request.delete.filter { exported.contains($0) })
        }
        FileHandle.standardOutput.write(Data("{\"deleted\":\(deleted)}\n".utf8))
        return .success
    }

    // MARK: - Import (new build)

    static func importKeys(from installedExecutable: String, service: String) -> ExitCode {
        let url = URL(fileURLWithPath: installedExecutable)
        guard let bytes = try? Data(contentsOf: url, options: .alwaysMapped),
              bytes.range(of: Data(marker.utf8)) != nil else {
            report("keychain hand-off: the installed build predates the hand-off; keys it saved must be entered again once")
            return .notSupportedByInstalledBuild
        }
        guard let own = ownDesignatedRequirement(),
              own.isCertificateBased || service.hasPrefix(testServicePrefix),
              staticCode(at: url, satisfies: own.requirement) else {
            report("keychain hand-off: the installed build is not signed like this one")
            return .identityMismatch
        }

        let process = Process()
        process.executableURL = url
        process.arguments = [exportFlag, serviceFlag, service]
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.standardError
        do { try process.run() } catch {
            report("keychain hand-off: could not start the installed build")
            return .exportFailed
        }
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        guard let line = readLine(from: output.fileHandleForReading, timeout: exportTimeout),
              let payload = try? JSONDecoder().decode(Payload.self, from: line),
              payload.marker == marker else {
            report("keychain hand-off: the installed build sent no keys")
            return .exportFailed
        }

        let items = LegacyKeychainItems(service: service)
        var moved: [String] = []
        var failed: [String] = []
        LegacyUserInteraction.disabled {
            for item in payload.items {
                let ref = SecretRef(name: item.ref)
                let secret = Secret(item.value)
                if (try? items.read(ref)) == secret {
                    moved.append(item.ref)
                    continue
                }
                do {
                    try items.write(secret, for: ref)
                    if (try? items.read(ref)) == secret { moved.append(item.ref) } else { failed.append(item.ref) }
                } catch {
                    failed.append(item.ref)
                }
            }
        }

        var deleted = 0
        if failed.isEmpty {
            let toDelete = LegacyUserInteraction.disabled {
                accountsToDelete(exported: payload.items) { items.readData(account: $0).status == errSecSuccess }
            }
            if var request = try? JSONEncoder().encode(DeleteRequest(delete: toDelete)) {
                request.append(0x0A)
                input.fileHandleForWriting.write(request)
                if let reply = readLine(from: output.fileHandleForReading, timeout: exportTimeout),
                   let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Int] {
                    deleted = object["deleted"] ?? 0
                }
            }
        }
        try? input.fileHandleForWriting.close()
        waitForExit(process, timeout: exportTimeout)

        report("keychain hand-off: \(moved.count) key(s) now readable by the new build"
            + (moved.isEmpty ? "" : " (\(moved.sorted().joined(separator: ", ")))")
            + "; \(deleted) old copy(ies) removed")
        guard failed.isEmpty else {
            report("keychain hand-off: could not move \(failed.sorted().joined(separator: ", ")); the installed build kept them")
            return .importFailed
        }
        return .success
    }

    // MARK: - Code signing

    struct OwnRequirement {
        var requirement: SecRequirement
        var isCertificateBased: Bool
    }

    static func ownDesignatedRequirement() -> OwnRequirement? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        var text: CFString?
        _ = SecRequirementCopyString(requirement, [], &text)
        let description = (text as String?) ?? ""
        return OwnRequirement(requirement: requirement, isCertificateBased: description.contains("certificate"))
    }

    static func parentSatisfies(_ requirement: SecRequirement) -> Bool {
        let parentID = getppid()
        guard parentID > 1 else { return false }
        var parent: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: parentID)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &parent) == errSecSuccess, let parent else {
            return false
        }
        return SecCodeCheckValidity(parent, [], requirement) == errSecSuccess && getppid() == parentID
    }

    static func staticCode(at url: URL, satisfies requirement: SecRequirement) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return false
        }
        return SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
    }

    // MARK: - Plumbing

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// Reads one newline-terminated line, giving up after `timeout`.
    static func readLine(from handle: FileHandle, timeout: TimeInterval) -> Data? {
        let box = LineBox()
        let done = DispatchSemaphore(value: 0)
        let reader = Thread {
            var buffer = Data()
            while true {
                guard let chunk = try? handle.read(upToCount: 1), let byte = chunk.first else { break }
                if byte == 0x0A { box.set(buffer); break }
                buffer.append(byte)
            }
            done.signal()
        }
        reader.start()
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.get()
    }

    private static func waitForExit(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
    }

    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var line: Data?
        func set(_ value: Data) { lock.withLock { line = value } }
        func get() -> Data? { lock.withLock { line } }
    }
}
