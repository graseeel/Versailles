import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

struct AppSignatureTests {
    private let old = AppVersionNumber("0.2.1")!, new = AppVersionNumber("0.2.2")!

    /// Local signatures have no team, so an expected team of nil goes past that check, to the next.
    private func refusal(_ app: URL, identifier: String = TinyApp.identifier, team: String? = nil) async -> UpdateRefusal? {
        let signature = AppSignature(identity: AppIdentity(identifier: identifier, team: team))
        let (new, old) = (new, old)
        do { try await TinyApp.offThePool { try signature.check(app, is: new, newerThan: old) } } catch { return error as? UpdateRefusal }
        return nil
    }

    @Test func refusesWhatIsNotTheSameAppFromTheSameTeamApproved() async throws {
        let folder = try TinyApp.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try TinyApp.make("0.2.2", at: folder.appending(path: "Versailles.app"))
        #expect(await refusal(app, identifier: "dev.versailles.app") == .otherApp)
        #expect(await refusal(app, team: "ABCDE12345") == .otherTeam)
        #expect(await refusal(app) == .notApproved)
        let link = folder.appending(path: "Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        #expect(await refusal(URL(fileURLWithPath: link.path)) == .unreadable)
        #expect(await refusal(folder.appending(path: "None.app")) == .unreadable)

        // One changed file is enough.
        try Data("other".utf8).write(to: app.appending(path: "Contents/Resources/what.txt"))
        #expect(await refusal(app) == .brokenSignature)
        let unsigned = try TinyApp.make("0.2.2", at: folder.appending(path: "Unsigned.app"), script: "exit 0", signed: false)
        #expect(await refusal(unsigned) == .brokenSignature)
    }

    /// Enough to bring back the copy that was in use: the same signer, whole.
    @Test func theCopyThatComesBackIsStillChecked() async throws {
        let folder = try TinyApp.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try TinyApp.make("0.2.1", at: folder.appending(path: "Versailles.app"))
        let signature = AppSignature(identity: AppIdentity(identifier: TinyApp.identifier, team: nil))
        try await TinyApp.offThePool { try signature.checkSigner(app, needsApproval: false) }
        try Data("other".utf8).write(to: app.appending(path: "Contents/Resources/what.txt"))
        await #expect(throws: UpdateRefusal.brokenSignature) {
            try await TinyApp.offThePool { try signature.checkSigner(app, needsApproval: false) }
        }
    }

    /// macOS keeps the permissions under the requirement of the running copy: one that does not meet it would lose them.
    @Test func aCopyThatWouldLoseThePermissionsIsRefused() async throws {
        let folder = try TinyApp.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = try TinyApp.make("0.2.1", at: folder.appending(path: "One.app"))
        let other = try TinyApp.make("0.2.2", at: folder.appending(path: "Other.app"), minimum: "14.1")
        var code: SecStaticCode?
        SecStaticCodeCreateWithPath(one as CFURL, [], &code)
        let signed = try #require(code)
        let identity = try #require(AppIdentity(of: signed))
        #expect(identity.identifier == TinyApp.identifier && identity.team == nil && identity.requirement != nil)
        let signature = AppSignature(identity: identity)
        try await TinyApp.offThePool { try signature.checkSigner(one, needsApproval: false) }
        await #expect(throws: UpdateRefusal.losesPermissions) {
            try await TinyApp.offThePool { try signature.checkSigner(other, needsApproval: false) }
        }
        #expect("\(identity)" == "AppIdentity" && !String(reflecting: identity).contains(TinyApp.identifier))
    }

    @Test func theSystemMustBeNewEnough() {
        let system = OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0)
        for good in ["14", "14.0", "14.5", "14.5.0", "13.6.9"] { #expect(AppSignature.runs(good, on: system), "\(good)") }
        for bad in ["14.5.1", "14.10", "15.0", "", "x", "14.x", "1.2.3.4"] { #expect(!AppSignature.runs(bad, on: system), "\(bad)") }
    }
}
