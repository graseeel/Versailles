import Foundation
import Testing
@testable import VersaillesMac

@Suite("ApplicationDisplayName")
struct ApplicationDisplayNameTests {
    private func makeBundle(named fileName: String, resources: (URL) throws -> Void) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dn-\(UUID().uuidString)", isDirectory: true)
        let bundle = root.appendingPathComponent("\(fileName).app", isDirectory: true)
        let resourcesURL = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)
        try resources(resourcesURL)
        return bundle
    }

    private func writeLocTable(_ table: [String: [String: String]], to resources: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: table, format: .binary, options: 0)
        try data.write(to: resources.appendingPathComponent("InfoPlist.loctable"))
    }

    @Test func locTableGivesThePortugueseNameAndKeepsTheBaseNameAsAlternate() throws {
        let bundle = try makeBundle(named: "Calculator") {
            try writeLocTable([
                "pt_BR": ["CFBundleDisplayName": "Calculadora"],
                "de": ["CFBundleDisplayName": "Rechner"],
            ], to: $0)
        }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let names = ApplicationDisplayName.resolve(
            bundleURL: bundle, infoPlist: ["CFBundleName": "Calculator"], preferredLanguages: ["pt-BR"]
        )
        #expect(names.display == "Calculadora")
        #expect(names.alternates == ["Calculator"])
    }

    @Test func englishSystemKeepsTheBaseName() throws {
        let bundle = try makeBundle(named: "Calculator") {
            try writeLocTable(["pt_BR": ["CFBundleDisplayName": "Calculadora"]], to: $0)
        }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let names = ApplicationDisplayName.resolve(
            bundleURL: bundle, infoPlist: ["CFBundleName": "Calculator"], preferredLanguages: ["en-US"]
        )
        #expect(names.display == "Calculator")
        #expect(names.alternates.isEmpty)
    }

    @Test func infoPlistStringsAreReadPerLanguage() throws {
        let bundle = try makeBundle(named: "Notes") { resources in
            let lproj = resources.appendingPathComponent("pt.lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try "\"CFBundleDisplayName\" = \"Notas\";\n".write(
                to: lproj.appendingPathComponent("InfoPlist.strings"), atomically: true, encoding: .utf8
            )
            try FileManager.default.createDirectory(
                at: resources.appendingPathComponent("en.lproj", isDirectory: true), withIntermediateDirectories: true
            )
        }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let plist: [String: Any] = ["CFBundleName": "Notes"]
        #expect(ApplicationDisplayName.resolve(bundleURL: bundle, infoPlist: plist, preferredLanguages: ["pt-BR"]).display == "Notas")
        #expect(ApplicationDisplayName.resolve(bundleURL: bundle, infoPlist: plist, preferredLanguages: ["en"]).display == "Notes")
    }

    @Test func fallsBackToTheFileNameWhenThePlistHasNoName() throws {
        let bundle = try makeBundle(named: "Zeta") { _ in }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let names = ApplicationDisplayName.resolve(bundleURL: bundle, infoPlist: [:], preferredLanguages: ["pt-BR"])
        #expect(names.display == "Zeta")
        #expect(names.alternates.isEmpty)
    }

    @Test func aDifferentDisplayNameAndBundleNameAreBothAlternates() throws {
        let bundle = try makeBundle(named: "Visual Studio Code") { _ in }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let names = ApplicationDisplayName.resolve(
            bundleURL: bundle,
            infoPlist: ["CFBundleDisplayName": "Code", "CFBundleName": "Code"],
            preferredLanguages: ["pt-BR"]
        )
        #expect(names.display == "Code")
        #expect(names.alternates == ["Visual Studio Code"])
    }
}
