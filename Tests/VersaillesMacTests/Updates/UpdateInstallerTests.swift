import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesMac

struct UpdateInstallerTests {
    private struct Refused: Error {}
    private let old = AppVersionNumber("0.2.1")!, new = AppVersionNumber("0.2.2")!

    /// The app in a folder of its own, and a new version already brought.
    private final class Place {
        let base: URL
        let app: URL
        let folder: UpdateFolder

        init(name: String = "Versailles.app") throws {
            base = try TinyApp.temporary()
            app = base.appending(path: "Applications/\(name)", directoryHint: .isDirectory)
            folder = UpdateFolder(root: base.appending(path: "Updates", directoryHint: .isDirectory))
            try TinyApp.make("0.2.1", at: app, script: "echo 0.2.1", signed: false)
            try folder.prepare()
            try TinyApp.make("0.2.2", at: folder.ready, script: "echo 0.2.2", signed: false)
        }

        deinit { try? FileManager.default.removeItem(at: base) }

        var version: String? { AppSignature.version(of: app)?.description }
        var left: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.root.path)) ?? []).sorted() }
    }

    private func installer(_ place: Place, check: @escaping @Sendable (URL, AppVersionNumber) throws -> Void = { _, _ in },
                           signer: @escaping @Sendable (URL) throws -> Void = { _ in }) -> UpdateInstaller {
        UpdateInstaller(folder: place.folder, check: check, checkSigner: signer)
    }

    @Test(arguments: ["Versailles.app", "Versailles cópia.app"])
    func theTwoCopiesChangePlacesAndBack(name: String) throws {
        let place = try Place(name: name), installer = installer(place)
        try installer.install(new, over: place.app, from: old)
        #expect(place.version == "0.2.2")
        let exchange = try #require(place.folder.exchange)
        #expect(AppSignature.version(of: exchange.other) == old, "the old one is kept until the new one opens")
        #expect(installer.undo(exchange))
        #expect(place.version == "0.2.1" && place.folder.refused == new && place.folder.exchange == nil)
    }

    @Test func theOldCopyIsOnlyDeletedOnceTheNewOneIsOpen() throws {
        let place = try Place(), installer = installer(place)
        try installer.install(new, over: place.app, from: old)
        installer.confirm(try #require(place.folder.exchange))
        #expect(place.version == "0.2.2" && place.left.isEmpty)
    }

    /// Whatever fails before the exchange leaves the app exactly as it was.
    @Test func aFailureOnTheWayChangesNothing() throws {
        do {
            let place = try Place()
            #expect(throws: Refused.self) { try installer(place, check: { _, _ in throw Refused() }).install(new, over: place.app, from: old) }
            #expect(place.version == "0.2.1" && place.left == ["ready"])
        }
        do {
            let place = try Place()
            try Data("#!/bin/sh\nexit 1\n".utf8).write(to: place.folder.ready.appending(path: "Contents/MacOS/Versailles"))
            #expect(throws: UpdateInstallError.doesNotStart) { try installer(place).install(new, over: place.app, from: old) }
            #expect(place.version == "0.2.1" && place.folder.refused == new && place.folder.exchange == nil)
        }
        do {
            let place = try Place(), app = place.app
            let vanishing = installer(place, check: { _, _ in try FileManager.default.removeItem(at: app) })
            #expect(throws: UpdateInstallError.swapFailed(ENOENT)) { try vanishing.install(new, over: app, from: old) }
            #expect(place.folder.exchange == nil && place.left == ["ready"])
        }
    }

    /// The person, or another installer, put a newer one there while this one was still open.
    @Test func whatIsNoLongerTheRunningVersionIsLeftAlone() throws {
        let place = try Place()
        try FileManager.default.removeItem(at: place.app)
        try TinyApp.make("0.2.3", at: place.app, script: "echo 0.2.3", signed: false)
        #expect(throws: UpdateInstallError.notTheRunningVersion) { try installer(place).install(new, over: place.app, from: old) }
        #expect(place.version == "0.2.3" && place.folder.exchange == nil && place.left == ["ready"])
    }

    /// What leaves may have lost anything, even all of it.
    @Test(arguments: ["Contents/Info.plist", ""])
    func theOldCopyComesBackOverADamagedOne(lost: String) throws {
        let place = try Place()
        try installer(place).install(new, over: place.app, from: old)
        let exchange = try #require(place.folder.exchange)
        try FileManager.default.removeItem(at: lost.isEmpty ? place.app : place.app.appending(path: lost))
        #expect(installer(place).undo(exchange))
        #expect(place.version == "0.2.1" && place.folder.refused == new && place.left == ["refused"])
    }

    /// Put there by hand after the exchange: neither the new version nor the old one.
    @Test func anotherVersionIsNotTakenOut() throws {
        let place = try Place()
        try installer(place).install(new, over: place.app, from: old)
        let exchange = try #require(place.folder.exchange)
        try FileManager.default.removeItem(at: place.app)
        try TinyApp.make("0.2.3", at: place.app, script: "echo 0.2.3", signed: false)
        #expect(!installer(place).undo(exchange) && place.version == "0.2.3")
    }

    @Test func aDamagedOldCopyDoesNotComeBack() throws {
        let place = try Place()
        try installer(place).install(new, over: place.app, from: old)
        let exchange = try #require(place.folder.exchange)
        #expect(!installer(place, signer: { _ in throw Refused() }).undo(exchange))
        #expect(place.version == "0.2.2")
    }

    @Test func takesTheAppOutOfARealImage() throws {
        let place = try Place(), files = place.base.appending(path: "files"), image = place.base.appending(path: "image.dmg")
        try TinyApp.make("0.2.3", at: files.appending(path: "Versailles.app"), script: "echo 0.2.3", signed: false)
        try TinyApp.run("/usr/bin/hdiutil", ["create", "-srcfolder", files.path, "-format", "UDZO", "-volname", "Tiny", image.path])
        let version = try #require(AppVersionNumber("0.2.3"))
        try installer(place).prepare(image, version: version)
        #expect(installer(place).readyVersion() == version && place.left == ["ready"])
        // Refused: what was ready before stays.
        #expect(throws: Refused.self) { try installer(place, check: { _, _ in throw Refused() }).prepare(image, version: version) }
        #expect(installer(place).readyVersion() == version)
        try Data("not an image".utf8).write(to: image)
        #expect(throws: UpdateInstallError.imageDidNotOpen) { try installer(place).prepare(image, version: version) }
        #expect(installer(place, check: { _, _ in throw Refused() }).readyVersion() == nil && place.left.isEmpty)
    }

    @Test func knowsWhereItCannotReplaceItself() throws {
        let place = try Place()
        #expect(UpdateInstaller.canReplace(place.app))
        #expect(!UpdateInstaller.canReplace(place.base.appending(path: "Versailles")))
        #expect(!UpdateInstaller.canReplace(URL(fileURLWithPath: "/Volumes/Versailles/Versailles.app")))
        #expect(!UpdateInstaller.canReplace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/Versailles.app")))
        #expect(!UpdateInstaller.canReplace(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.app.deletingLastPathComponent().path)
        #expect(!UpdateInstaller.canReplace(place.app))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.app.deletingLastPathComponent().path)
    }

    // MARK: The passage

    private func exchanged(_ place: Place) throws -> UpdateFolder.Exchange {
        try installer(place).install(new, over: place.app, from: old)
        return try #require(place.folder.exchange)
    }

    @Test func theNewVersionOpensAfterTheOldOneLeaves() throws {
        let place = try Place(), exchange = try exchanged(place)
        var alive = 3, opened: [URL] = [], turns = 0
        let ending = UpdateHandoff.followed(exchange, after: 1, installer: installer(place), world: .init(
            isAlive: { _ in alive -= 1; return alive > 0 }, isRunning: { _ in true },
            open: { #expect(alive == 0); opened.append($0); return true },
            pause: { turns += 1; if turns == 8 { installer(place).confirm(exchange) } }))
        #expect(ending == .opened && opened == [place.app] && place.version == "0.2.2")
    }

    @Test func aNewVersionThatDoesNotOpenGivesThePlaceBack() throws {
        // It does not open, opens and falls, or never shows up.
        for (opens, runs) in [(false, []), (true, [false, true, true, false]), (true, [])] as [(Bool, [Bool])] {
            let place = try Place(), exchange = try exchanged(place)
            var runs = runs, opened = 0
            let ending = UpdateHandoff.followed(exchange, after: 1, installer: installer(place), world: .init(
                isAlive: { _ in false }, isRunning: { _ in runs.isEmpty ? false : runs.removeFirst() },
                open: { _ in opened += 1; return opened > 1 || opens }, pause: {}, patience: 20))
            #expect(ending == .putBack && opened == 2 && place.version == "0.2.1" && place.folder.refused == new)
        }
    }

    @Test func aSlowNewVersionIsLeftAlone() throws {
        let place = try Place(), exchange = try exchanged(place)
        let ending = UpdateHandoff.followed(exchange, after: 1, installer: installer(place), world: .init(
            isAlive: { _ in false }, isRunning: { _ in true }, open: { _ in true }, pause: {}, patience: 20))
        #expect(ending == .stillOpening && place.version == "0.2.2")
    }

    /// Nothing follows a version put in while quitting: the new one counts its own openings.
    @Test func openingsThatNeverGetToTheEndBringTheOldOneBack() throws {
        let place = try Place()
        _ = try exchanged(place)
        var opened: [URL] = []
        for launch in 1...UpdateHandoff.launchLimit + 1 {
            let exchange = try #require(place.folder.exchange)
            let left = UpdateHandoff.begin(exchange, current: new, installer: installer(place)) { opened.append($0); return true }
            #expect(left == (launch > UpdateHandoff.launchLimit))
        }
        #expect(opened == [place.app] && place.version == "0.2.1" && place.folder.refused == new)
    }

    /// The power went right before the exchange: the app is the old one, whole, and what was left goes away.
    @Test func aPowerCutBeforeTheExchangeLeavesTheOldOne() throws {
        let place = try Place(), folder = try place.folder.temporary(besides: place.app)
        let exchange = UpdateFolder.Exchange(from: "0.2.1", to: "0.2.2", app: place.app, folder: folder)
        try TinyApp.make("0.2.2", at: exchange.other, script: "exit 0", signed: false)
        try place.folder.write(exchange)
        place.folder.clean()
        #expect(FileManager.default.fileExists(atPath: folder.path), "not while its answer is pending")
        #expect(!UpdateHandoff.begin(exchange, current: old, installer: installer(place)) { _ in true })
        #expect(place.version == "0.2.1" && place.left == ["ready"])
    }

    @Test func onlyItsOwnFoldersAreDeleted() throws {
        let place = try Place()
        UpdateFolder.remove(place.app)
        #expect(place.version == "0.2.1")
    }

    @Test func aProgramThatHangsOrSaysAnotherVersionDoesNotStart() throws {
        let place = try Place()
        #expect(UpdateHandoff.starts(place.app, old) && !UpdateHandoff.starts(place.app, new))
        #expect(UpdateHandoff.runIfRequested(arguments: ["Versailles", UpdateHandoff.probe]) == 0)
        #expect(!UpdateHandoff.isRunning(place.app))
        // This very process, seen by its path.
        let program = Process()
        try TinyApp.make("0.2.4", at: place.base.appending(path: "Sleep.app"), signed: false)
        let sleeper = place.base.appending(path: "Sleep.app/Contents/MacOS/Versailles")
        try FileManager.default.removeItem(at: sleeper)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: sleeper)
        try TinyApp.run("/usr/bin/codesign", ["--force", "--sign", "-", sleeper.path])
        program.executableURL = sleeper
        program.arguments = ["20"]
        try program.run()
        defer { program.terminate() }
        #expect(UpdateHandoff.isRunning(place.base.appending(path: "Sleep.app")))
    }
}
