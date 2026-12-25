import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesWindows
import WinSDK

@Suite struct WindowsUpdateSignatureTests {
    private static let canMakeDirectoryLinks: Bool = {
        let root = FileManager.default.temporaryDirectory.appending(path: "link-capability-" + UUID().uuidString)
        let target = root.appending(path: "target")
        let link = root.appending(path: "link")
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let made = target.path.withCString(encodedAs: UTF16.self) { destination in
            link.path.withCString(encodedAs: UTF16.self) { place in
                CreateSymbolicLinkW(place, destination, DWORD(SYMBOLIC_LINK_FLAG_DIRECTORY | SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) != 0
            }
        }
        if made { try? FileManager.default.removeItem(at: link) }
        return made
    }()

    @Test func anEmptyKeyNeverAcceptsASignature() {
        #expect(!UpdateReleaseSignature.verify(message: Data("abc".utf8), signature: Data(repeating: 1, count: 64), publicKey: []))
        #expect(UpdateReleaseSignature.publicKey.isEmpty)
    }

    @Test func refusalWordsAreShortInBothLanguages() {
        let portuguese = UpdateText(preferredLanguages: ["pt-BR"])
        let english = UpdateText(preferredLanguages: ["en-US"])
        #expect(portuguese.refusal(.brokenSignature) == "A assinatura não confere. Nada foi instalado.")
        #expect(english.refusal(.brokenSignature) == "The signature does not match. Nothing was installed.")
        #expect(portuguese.refusal(.swappedFolder) == "A pasta da atualização foi trocada por um atalho. Nada foi instalado.")
        #expect(english.refusal(.swappedFolder) == "The update folder was swapped for a shortcut. Nothing was installed.")
        #expect(portuguese.refusal(.swapFailed) == "Não deu para voltar à versão anterior. Não tente esta versão de novo.")
        #expect(english.refusal(.swapFailed) == "Couldn't return to the previous version. Don't try this version again.")
    }

    @Test func opensslSignatureIsCheckedByWindows() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sign-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appending(path: "ephemeral.pem"), publicDER = folder.appending(path: "public.der")
        let message = folder.appending(path: "message.sha256"), signature = folder.appending(path: "message.sig")
        try Data("0123456789abcdef  Versailles-Setup-0.2.2.exe\n".utf8).write(to: message)
        let openssl = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ";")
            .map(String.init)
            .map { URL(fileURLWithPath: $0).appending(path: "openssl.exe") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let openssl else { throw UpdateRefusal.unreadable }
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = openssl
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw UpdateRefusal.unreadable }
        }
        try run(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key.path])
        try run(["ec", "-in", key.path, "-pubout", "-outform", "DER", "-out", publicDER.path])
        try run(["dgst", "-sha256", "-sign", key.path, "-out", signature.path, message.path])
        let der = try Data(contentsOf: publicDER)
        guard der.count >= 64 else { throw UpdateRefusal.unreadable }
        let publicKey = Array(der.suffix(64))
        let bytes = try Data(contentsOf: message), signed = try Data(contentsOf: signature)
        #expect(UpdateReleaseSignature.verify(message: bytes, signature: signed, publicKey: publicKey))
        #expect(!UpdateReleaseSignature.verify(message: Data("trocado".utf8), signature: signed, publicKey: publicKey))
        #expect(!UpdateReleaseSignature.verify(message: bytes, signature: Data(repeating: 1, count: signed.count), publicKey: publicKey))
    }

    @Test func opensslDerBecomesTheRawBytesWindowsWants() throws {
        // A made-up DER: r = 1, s = 2. Not a real signature.
        let der = Data([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02])
        let raw = try #require(UpdateReleaseSignature.derToRaw(der))
        #expect(raw.count == 64)
        #expect(raw[31] == 1 && raw[63] == 2)
        #expect(UpdateReleaseSignature.raw(raw) == raw)
        #expect(UpdateReleaseSignature.derToRaw(Data([0x30, 0x00])) == nil)
    }

    /// The steps of the first download, where none of the folders was made yet. Asking for one of them that is not there stopped
    /// it before it began, and no update ever came by itself.
    @Test func theFirstDownloadFindsNoFolderAndStillComes() throws {
        let folder = WindowsUpdateFolder(root: FileManager.default.temporaryDirectory.appending(path: "first-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.root) }
        let current = try #require(AppVersionNumber("0.0.2")), next = try #require(AppVersionNumber("0.0.3"))
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: folder.root,
                                           verify: { _, _, _ in true })
        #expect(try install.readyVersion() == nil)
        try folder.clean()
        let name = UpdateFeed.fileName(of: next, on: .windows)
        let file = try folder.temporary().appending(path: name), bytes = Data("instalador".utf8)
        try bytes.write(to: file)
        let digest = try #require(WindowsVoiceModels.sha256(file))
        try install.prepare(file, version: next, size: bytes.count, digest: digest, list: Data("\(digest)  \(name)\n".utf8), signature: Data("x".utf8))
        #expect(try install.readyVersion() == next)
        try folder.discardReady()
        #expect(try install.readyVersion() == nil, "and again after it is thrown away")
    }

    /// The user folder on another disk through a shortcut, a full disk, no permission: the app closed without a word.
    @Test func withNoFolderForUpdatesTheAppStillOpens() {
        func start(_ arguments: String...) -> Int32? {
            WindowsUpdateHandoff.runIfRequested(arguments: ["Versailles.exe"] + arguments) { throw UpdateRefusal.swappedFolder }
        }
        #expect(start() == nil)
        #expect(start("--hidden") == nil)
        #expect(start(WindowsUpdateHandoff.follow, "12") == 1, "an update without its folder does not go on")
    }

    @Test func aWrongNameOrAnOlderVersionIsRefused() throws {
        let folder = WindowsUpdateFolder(root: FileManager.default.temporaryDirectory.appending(path: "upd-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.root) }
        try folder.prepare()
        let current = try #require(AppVersionNumber("0.0.2"))
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: folder.root,
                                           verify: { _, _, _ in true })
        let file = folder.root.appending(path: "Versailles-Setup-0.0.1.exe")
        try Data("x".utf8).write(to: file)
        #expect(throws: WindowsUpdateInstallError.wrongVersion) {
            try install.check(installer: file, version: try #require(AppVersionNumber("0.0.1")), size: 1,
                              digest: String(repeating: "a", count: 64), list: Data(), signature: Data())
        }
        let other = folder.root.appending(path: "Other.exe")
        try Data("x".utf8).write(to: other)
        #expect(throws: WindowsUpdateInstallError.wrongName) {
            try install.check(installer: other, version: try #require(AppVersionNumber("0.0.3")), size: 1,
                              digest: String(repeating: "a", count: 64), list: Data(), signature: Data())
        }
    }

    @Test(.enabled(if: canMakeDirectoryLinks, "Windows did not allow a directory symbolic link in this session"))
    func aFolderSwappedForAShortcutIsRefusedWithoutTouchingItsTarget() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "link-" + UUID().uuidString)
        let target = root.appending(path: "target")
        let link = root.appending(path: "Updates")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: root)
        }
        let sentinel = target.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: sentinel)
        let made = target.path.withCString(encodedAs: UTF16.self) { destination in
            link.path.withCString(encodedAs: UTF16.self) { place in
                CreateSymbolicLinkW(place, destination, DWORD(SYMBOLIC_LINK_FLAG_DIRECTORY | SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) != 0
            }
        }
        #expect(made, "the link had to be created for this test (error \(GetLastError()))")
        let folder = WindowsUpdateFolder(root: link)
        #expect(folder.isSwapped(link))
        #expect(throws: UpdateRefusal.swappedFolder) { try folder.prepare() }
        #expect(throws: UpdateRefusal.swappedFolder) { try folder.temporary() }
        #expect(throws: UpdateRefusal.swappedFolder) { try folder.discardReady() }
        #expect(throws: UpdateRefusal.swappedFolder) { try folder.write(nil) }
        #expect(try Data(contentsOf: sentinel) == Data("keep".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["keep.txt"])
    }

    @Test func threeOpeningsThatNeverFinishBringTheOldOneBack() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "roll-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "app")
        let previous = root.appending(path: "previous")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        let current = try #require(AppVersionNumber("0.0.3"))
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: app,
                                           verify: { _, _, _ in true })
        var exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: app, folder: previous)
        try folder.write(exchange)
        var opened: [URL] = []
        for launch in 1...WindowsUpdateHandoff.launchLimit + 1 {
            exchange = try #require(folder.exchange)
            let left = WindowsUpdateHandoff.begin(exchange, current: current, install: install)
            #expect(left == (launch > WindowsUpdateHandoff.launchLimit))
            if left { opened.append(app) }
        }
        #expect(opened == [app])
        #expect(try String(contentsOf: app.appending(path: "version.txt"), encoding: .utf8) == "0.0.2")
        #expect(folder.refused == current)
    }

    @Test func anInstallerChangedAfterTheOldAppLeavesIsNotRun() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "recheck-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "app"), previous = root.appending(path: "previous")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.ready, withIntermediateDirectories: true)
        let name = "Versailles-Setup-0.0.3.exe"
        let installer = folder.installer(named: name)
        let original = Data("instalador integro".utf8)
        try original.write(to: installer)
        let digest = WindowsVoiceModels.sha256(installer)!
        let list = Data("\(digest)  \(name)\n".utf8)
        try list.write(to: folder.ready.appending(path: name + ".sha256"))
        try Data("assinatura".utf8).write(to: folder.ready.appending(path: name + ".sha256.sig"))
        let current = try #require(AppVersionNumber("0.0.2"))
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: app,
                                           verify: { _, _, _ in true })
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: app, folder: previous, reopen: true)
        try folder.write(exchange)
        var runs = 0, opened: [URL] = []
        let ending = WindowsUpdateHandoff.followed(exchange, after: 1, installer: installer, reopen: true,
                                                   install: install, world: .init(isAlive: { _ in
            try? Data("trocado".utf8).write(to: installer)
            return false
        }, open: { opened.append($0); return true }, runInstaller: { _, _ in runs += 1; return true }, pause: {}))
        #expect(ending == .putBack)
        #expect(runs == 0)
        #expect(opened == [app])
        #expect(try String(contentsOf: app.appending(path: "version.txt"), encoding: .utf8) == "0.0.2")
        #expect(folder.refused == AppVersionNumber("0.0.3"))
    }

    @Test func anInstallerThatFailsBringsTheOldFolderBack() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "follow-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "app"), previous = root.appending(path: "previous")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.ready, withIntermediateDirectories: true)
        let name = "Versailles-Setup-0.0.3.exe"
        let installer = folder.installer(named: name)
        try Data("instalador".utf8).write(to: installer)
        let digest = WindowsVoiceModels.sha256(installer)!
        try Data("\(digest)  \(name)\n".utf8).write(to: folder.ready.appending(path: name + ".sha256"))
        try Data("assinatura".utf8).write(to: folder.ready.appending(path: name + ".sha256.sig"))
        let current = try #require(AppVersionNumber("0.0.2"))
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: app,
                                           verify: { _, _, _ in true })
        let exchange = WindowsUpdateFolder.Exchange(from: "0.0.2", to: "0.0.3", app: app, folder: previous, reopen: true)
        try folder.write(exchange)
        var opened: [URL] = []
        let ending = WindowsUpdateHandoff.followed(exchange, after: 1, installer: root.appending(path: "setup.exe"), reopen: true,
                                                   install: install, world: .init(isAlive: { _ in false },
                                                                                  open: { opened.append($0); return true },
                                                                                  runInstaller: { _, _ in false }, pause: {}))
        #expect(ending == .putBack)
        #expect(opened == [app])
        #expect(try String(contentsOf: app.appending(path: "version.txt"), encoding: .utf8) == "0.0.2")
        #expect(folder.refused == AppVersionNumber("0.0.3"))
    }
}
