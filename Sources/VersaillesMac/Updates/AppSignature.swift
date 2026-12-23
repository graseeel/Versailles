import Foundation
import Security
import VersaillesRuntime

/// Why a copy of the app does not get in.
enum UpdateRefusal: Error, Equatable {
    case unreadable
    case brokenSignature
    case otherApp
    case otherTeam
    /// Not signed for distribution, or not approved by Apple.
    case notApproved
    /// macOS would take it for another app and ask for every permission again.
    case losesPermissions
    case wrongVersion
    case needsNewerSystem
}

/// Who signed the app that is running. Read from its own signature, never written down.
struct AppIdentity: Sendable, CustomStringConvertible, CustomReflectable {
    let identifier: String
    let team: String?
    /// What macOS keeps the permissions under.
    let requirement: Data?

    var description: String { "AppIdentity" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    static func running() -> AppIdentity? {
        var code: SecCode?
        var still: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still else { return nil }
        return AppIdentity(of: still)
    }

    init(identifier: String, team: String?, requirement: Data? = nil) {
        (self.identifier, self.team, self.requirement) = (identifier, team, requirement)
    }

    init?(of code: SecStaticCode) {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let information = information as? [String: Any],
              let identifier = information[kSecCodeInfoIdentifier as String] as? String else { return nil }
        var requirement: SecRequirement?
        var data: CFData?
        if SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement {
            SecRequirementCopyData(requirement, [], &data)
        }
        self.init(identifier: identifier, team: information[kSecCodeInfoTeamIdentifier as String] as? String,
                  requirement: data as Data?)
    }
}

/// The trust in an update: Apple's signature, from the same team as the app that is running.
struct AppSignature: Sendable {
    let identity: AppIdentity

    private static let thorough = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    /// Signed for distribution by this team and approved by Apple. The ticket travels with the app: no network.
    private func approved(_ team: String) -> String {
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(team)\" and notarized"
    }

    /// Everything a new version must be.
    func check(_ app: URL, is version: AppVersionNumber, newerThan current: AppVersionNumber,
               system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) throws {
        try checkSigner(app, needsApproval: true)
        guard let plist = Self.information(of: app), plist["CFBundleIdentifier"] as? String == identity.identifier else {
            throw UpdateRefusal.otherApp
        }
        guard version > current, (plist["CFBundleShortVersionString"] as? String).flatMap(AppVersionNumber.init) == version
        else { throw UpdateRefusal.wrongVersion }
        guard let minimum = plist["LSMinimumSystemVersion"] as? String, Self.runs(minimum, on: system) else {
            throw UpdateRefusal.needsNewerSystem
        }
    }

    /// The same app from the same team, whole. Without `needsApproval`, enough for the copy that was already running.
    func checkSigner(_ app: URL, needsApproval: Bool) throws {
        let values = try? app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true, let code = Self.code(at: app) else {
            throw UpdateRefusal.unreadable
        }
        guard SecStaticCodeCheckValidity(code, Self.thorough, nil) == errSecSuccess, let signed = AppIdentity(of: code) else {
            throw UpdateRefusal.brokenSignature
        }
        guard signed.identifier == identity.identifier else { throw UpdateRefusal.otherApp }
        guard signed.team == identity.team else { throw UpdateRefusal.otherTeam }
        if needsApproval {
            guard let team = identity.team, Self.satisfies(code, approved(team)) else { throw UpdateRefusal.notApproved }
        }
        if let data = identity.requirement {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithData(data as CFData, [], &requirement) == errSecSuccess,
                  SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else {
                throw UpdateRefusal.losesPermissions
            }
        }
    }

    /// The image, before the system opens it.
    func checkImage(_ image: URL) throws {
        guard let code = Self.code(at: image), SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else {
            throw UpdateRefusal.brokenSignature
        }
        guard let team = identity.team, Self.satisfies(code, approved(team)) else { throw UpdateRefusal.notApproved }
    }

    static func information(of app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func version(of app: URL) -> AppVersionNumber? {
        (information(of: app)?["CFBundleShortVersionString"] as? String).flatMap(AppVersionNumber.init)
    }

    static func runs(_ minimum: String, on system: OperatingSystemVersion) -> Bool {
        let parts = minimum.split(separator: ".").map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return false }
        let numbers = parts.compactMap { $0 } + [0, 0]
        return (numbers[0], numbers[1], numbers[2]) <= (system.majorVersion, system.minorVersion, system.patchVersion)
    }

    private static func code(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    private static func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
