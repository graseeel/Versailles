import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

/// The catalog the test Mac produced on 20/12/2026 had two apps answering to "Ardia": the installed one and a
/// development copy whose Info.plist says "Ardia Dev" but whose FILE is called "Ardia.app". This rebuilds that
/// shape in a temporary folder, with the other things that must never count: a helper nested inside another
/// app's package and a copy in the Trash.
@Suite("Installed applications with the same name")
struct InstalledApplicationSameNameScanTests {
    @Test func onlyTheInstalledAppAnswersToItsNameAndTheOthersDoNotCount() async throws {
        try await withTemporaryDirectory { root in
            let applications = try folder(root, "Applications")
            let scratch = try folder(root, "Developer/scratch/app")
            let trash = try folder(root, "Home/.Trash")
            let other = try makeBundle(in: applications, file: "Other", display: "Other", bundleID: "com.other.app")
            let nested = try folder(other, "Contents/Helpers")

            let installed = try makeBundle(in: applications, file: "Ardia", display: "Ardia", bundleID: "com.ardia.browser")
            let developmentCopy = try makeBundle(in: scratch, file: "Ardia", display: "Ardia Dev", bundleID: "dev.ardia.browser")
            let helper = try makeBundle(in: nested, file: "Ardia", display: "Ardia", bundleID: "com.other.ardia-helper")
            let trashed = try makeBundle(in: trash, file: "Ardia", display: "Ardia", bundleID: "com.ardia.old")

            let apps = try await InstalledApplicationScanner().scanFolders(
                roots: [applications],
                spotlightApps: [developmentCopy, helper, trashed, installed]
            )

            // The helper inside another package and the copy in the Trash are not applications of the person.
            #expect(Set(apps.map(\.bundleID)) == ["com.other.app", "com.ardia.browser", "dev.ardia.browser"])
            let copy = try #require(apps.first { $0.bundleID == "dev.ardia.browser" })
            #expect(copy.displayName == "Ardia Dev")
            #expect(copy.alternateNames.contains("Ardia"), "the file name joins the names: \(copy.alternateNames)")

            // Exactly what the person says opens the installed app, and the copy keeps its own name.
            let catalog = InstalledAppsCatalog(initialApps: apps)
            #expect(catalog.resolveExact(name: "Ardia")?.bundleID == "com.ardia.browser")
            #expect(catalog.resolve(name: "ardia")?.bundleID == "com.ardia.browser")
            #expect(catalog.resolve(name: "Ardia Dev")?.bundleID == "dev.ardia.browser")
        }
    }

    @Test func aSpokenCommandOpensTheInstalledAppDespiteTheCopy() async throws {
        try await withTemporaryDirectory { root in
            let applications = try folder(root, "Applications")
            let scratch = try folder(root, "Developer/scratch/app")
            _ = try makeBundle(in: applications, file: "Ardia", display: "Ardia", bundleID: "com.ardia.browser")
            let copy = try makeBundle(in: scratch, file: "Ardia", display: "Ardia Dev", bundleID: "dev.ardia.browser")
            let apps = try await InstalledApplicationScanner().scanFolders(roots: [applications], spotlightApps: [copy])
            let resolver = InstalledAppResolver(apps: apps)
            #expect(resolver.resolve(command: "abre o Ardia")?.bundleID == "com.ardia.browser")
            #expect(resolver.resolve(command: "open Ardia Dev")?.bundleID == "dev.ardia.browser")
        }
    }
}

private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("apps-same-name-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try await body(url)
}

private func folder(_ root: URL, _ path: String) throws -> URL {
    let url = root.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// An application bundle whose FILE name and DISPLAY name can differ, like a build of an app under another name.
@discardableResult
private func makeBundle(in parent: URL, file: String, display: String, bundleID: String) throws -> URL {
    let app = parent.appendingPathComponent("\(file).app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleName": display, "CFBundleDisplayName": display, "CFBundleIdentifier": bundleID,
        "CFBundleExecutable": file.lowercased(), "CFBundlePackageType": "APPL",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    return app
}
