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

    @Test func theAppHasAKeyAndAnEmptyOneNeverAcceptsASignature() throws {
        #expect(UpdateReleaseSignature.publicKey.count == 64)
        let key = try PassingKey(), message = Data("abc".utf8), signature = try key.sign(message)
        #expect(UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: key.publicKey))
        #expect(!UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: []))
        #expect(!UpdateReleaseSignature.verify(message: message, signature: signature), "the one of the app is not a test key")
    }

    @Test func onlyTheInstalledAppReplacesItself() {
        let app = URL(fileURLWithPath: #"C:\Programs\Versailles"#), copy = URL(fileURLWithPath: #"C:\Downloads\Versailles"#)
        #expect(WindowsUpdateInstall.canReplace(app, installed: app))
        #expect(!WindowsUpdateInstall.canReplace(copy, installed: app))
        #expect(!WindowsUpdateInstall.canReplace(copy, installed: nil), "never installed")
        #expect(!WindowsUpdateInstall.canReplace(app, publicKey: [], installed: app))
    }

    /// What is wrong with a release, all the way from the list of versions to what the person reads.
    enum Release: CaseIterable {
        case good, signedByAnother, digestChanged, installerChanged, unsigned
    }

    @MainActor @Test(arguments: Release.allCases, [true, false])
    func onlyWhatWasSignedByWhoPublishesIsBrought(_ release: Release, installed: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "release-" + UUID().uuidString)
        let suite = "VersaillesTests-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates")), files = root.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let current = try #require(AppVersionNumber("0.0.2")), next = try #require(AppVersionNumber("0.0.3"))
        let name = UpdateFeed.fileName(of: next, on: .windows)
        let setup = files.appending(path: name), list = files.appending(path: name + ".sha256")
        func publish(_ content: String) throws -> Data {
            try Data(content.utf8).write(to: setup)
            let text = Data("\(try #require(WindowsVoiceModels.sha256(setup)))  \(name)\n".utf8)
            try text.write(to: list)
            return text
        }
        let key = try PassingKey(), signature = try key.sign(publish("installer"))
        if release == .digestChanged { _ = try publish("INSTALLER") }
        if release == .installerChanged { try Data("INSTALLER".utf8).write(to: setup) }
        try signature.write(to: files.appending(path: name + ".sha256.sig"))
        let assets = [name, name + ".sha256"] + (release == .unsigned ? [] : [name + ".sha256.sig"])
        let feed = files.appending(path: "feed.json")
        try Data("""
        {"tag_name": "v0.0.3", "assets": [\(assets.map {
            #"{"name": "\#($0)", "size": 9, "browser_download_url": "\#(files.appending(path: $0).absoluteString)"}"#
        }.joined(separator: ","))]}
        """.utf8).write(to: feed)

        // The key of the app is another one for whoever does not have its pair.
        let expected = release == .signedByAnother ? UpdateReleaseSignature.publicKey : key.publicKey
        let source = try #require(UpdateSource(localFeed: feed.absoluteString))
        var work = UpdateModel.Work.live(app: root, current: current, source: source, folder: folder, publicKey: expected)
        work.hasPower = { true }
        let model = UpdateModel(current: current, canReplace: WindowsUpdateInstall.canReplace(root, publicKey: expected, installed: installed ? root : nil),
                                settings: UpdateSettings(defaults: defaults), work: work)
        var pages: [URL] = []
        model.openPage = { pages.append($0) }
        await model.look(asked: true)

        let isBrought = release == .good && installed
        #expect(model.phase == (isBrought ? .ready(next) : .available(next)))
        #expect(FileManager.default.fileExists(atPath: folder.installer(named: name).path) == isBrought)
        let refusal: UpdateRefusal? = switch release {
        case _ where !installed: nil
        case .good, .unsigned: nil
        case .signedByAnother, .digestChanged: .brokenSignature
        case .installerChanged: .wrongDigest
        }
        #expect(model.lastRefusal == refusal)
        model.openChanges(of: next)
        #expect(pages == [UpdateSource.page(of: next)])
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

    /// Made once with `openssl dgst -sha256 -sign`, as in `scripts/sign-windows-update.sh`. Its private key was thrown away.
    @Test func opensslSignatureIsCheckedByWindows() throws {
        let message = Data("3cd492e850ae757a18f455783b25fe60f15354d84c1002fe987a15b18531c5c6  Versailles-Setup-0.2.2.exe\n".utf8)
        let publicKey = try #require(UpdateReleaseSignature.key(from: """
            c788d789a0d7ee0da21dff2ea63e4b727f8ada8d4c6490a3665a3d2e626a6774\
            4298a48794639041d5ff122712ffd6708f52e2b53da6d4667f1f59939777a010
            """))
        let signature = try #require(Data(base64Encoded: """
            MEUCIQC41BAa25MuugCeEkJEkvluAzZ2rQTZgJMWKG0bIB+2dwIgRCtE1DTn2pVSY6WcU5Z0OWfAQHfZSBdw81DqwRbf4xU=
            """))
        expectOnlyItsOwn(message, signature, publicKey)
    }

    @Test func aFreshSignatureInTheFormOfOpensslIsCheckedByWindows() throws {
        let key = try PassingKey()
        // The first bit of a number changes how DER writes it: some of these have it and some do not.
        for turn in 0..<16 {
            let message = Data("\(String(repeating: "a", count: 64))  Versailles-Setup-0.2.\(turn).exe\n".utf8)
            expectOnlyItsOwn(message, try key.sign(message), key.publicKey)
        }
        let message = Data("abc".utf8)
        #expect(!UpdateReleaseSignature.verify(message: message, signature: try PassingKey().sign(message), publicKey: key.publicKey),
                "signed by someone else")
    }

    private func expectOnlyItsOwn(_ message: Data, _ signature: Data, _ publicKey: [UInt8]) {
        #expect(signature.first == 0x30 && signature.count > 64, "DER, not the raw bytes")
        #expect(UpdateReleaseSignature.verify(message: message, signature: signature, publicKey: publicKey))
        #expect(!UpdateReleaseSignature.verify(message: message + Data(" ".utf8), signature: signature, publicKey: publicKey))
        var changed = signature
        changed[changed.count - 1] ^= 1
        #expect(!UpdateReleaseSignature.verify(message: message, signature: changed, publicKey: publicKey))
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

    /// The app may be closed at any moment of it, and half a version would be thrown away at the next opening and not brought again.
    @Test func aVersionIsOnlyInItsPlaceOnceItIsWholeAndChecked() throws {
        let folder = WindowsUpdateFolder(root: FileManager.default.temporaryDirectory.appending(path: "whole-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: folder.root) }
        let current = try #require(AppVersionNumber("0.0.2")), next = try #require(AppVersionNumber("0.0.3"))
        let isThere = Locked<[Bool]>([])
        let install = WindowsUpdateInstall(folder: folder, current: current, publicKey: [], app: folder.root) { _, _, _ in
            isThere.update { $0.append(FileManager.default.fileExists(atPath: folder.ready.path)) }
            return true
        }
        let name = UpdateFeed.fileName(of: next, on: .windows)
        let file = try folder.temporary().appending(path: name), bytes = Data("instalador".utf8)
        try bytes.write(to: file)
        let digest = try #require(WindowsVoiceModels.sha256(file))
        try install.prepare(file, version: next, size: bytes.count, digest: digest, list: Data("\(digest)  \(name)\n".utf8), signature: Data("x".utf8))
        #expect(isThere.value == [false, false])
        #expect(try install.readyVersion() == next)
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
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        let previous = folder.previous
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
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
        let app = root.appending(path: "app")
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        let previous = folder.previous
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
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
        let ending = WindowsUpdateHandoff.followed(exchange, after: 1, reopen: true,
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
        let app = root.appending(path: "app")
        let folder = WindowsUpdateFolder(root: root.appending(path: "Updates"))
        try folder.prepare()
        let previous = folder.previous
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: app.appending(path: "Versailles.exe"))
        try Data("old".utf8).write(to: previous.appending(path: "Versailles.exe"))
        try Data("0.0.3".utf8).write(to: app.appending(path: "version.txt"))
        try Data("0.0.2".utf8).write(to: previous.appending(path: "version.txt"))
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
        var opened: [URL] = [], ran: [URL] = []
        let ending = WindowsUpdateHandoff.followed(exchange, after: 1, reopen: true,
                                                   install: install, world: .init(isAlive: { _ in false },
                                                                                  open: { opened.append($0); return true },
                                                                                  runInstaller: { file, _ in ran.append(file); return false },
                                                                                  pause: {}))
        #expect(ending == .putBack)
        #expect(ran == [installer])
        #expect(opened == [app])
        #expect(try String(contentsOf: app.appending(path: "version.txt"), encoding: .utf8) == "0.0.2")
        #expect(folder.refused == AppVersionNumber("0.0.3"))
    }
}
