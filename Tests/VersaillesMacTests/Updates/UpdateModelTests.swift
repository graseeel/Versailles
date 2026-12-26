#if canImport(AppKit)
import AppKit
import SwiftUI
#endif
import Foundation
#if canImport(os)
import os
#endif
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@MainActor
final class UpdateModelTests {
    /// GitHub, the disk and the clock, all pretend.
    private final class Bench: @unchecked Sendable {
        struct State {
            var offer: UpdateOffer?
            var offerFails = false
            var bringFails: (any Error)?
            var installFails = false
            var ready: AppVersionNumber?
            var refused: AppVersionNumber?
            var power = true
            var log: [String] = []
            var updated: AppVersionNumber?
            var opensAgain: Bool?
        }

        let state = OSAllocatedUnfairLock(initialState: State())
        var log: [String] { state.withLock { $0.log } }

        func work() -> UpdateModel.Work {
            @Sendable func log(_ line: String) { state.withLock { $0.log.append(line) } }
            return .init(
                offer: { log("look"); return try self.state.withLock { if $0.offerFails { throw URLError(.timedOut) }; return $0.offer } },
                bring: { offer in
                    log("bring")
                    try self.state.withLock { if let error = $0.bringFails { throw error }; $0.ready = offer.version }
                },
                ready: { self.state.withLock { $0.ready } },
                discard: { self.state.withLock { $0.ready = nil } },
                refused: { self.state.withLock { $0.refused } },
                install: { _, opensAgain in
                    log("install")
                    try self.state.withLock {
                        $0.opensAgain = opensAgain
                        if $0.installFails { throw URLError(.unknown) }
                    }
                },
                follow: { log("follow"); return true },
                confirm: { self.state.withLock { $0.updated } },
                hasPower: { self.state.withLock { $0.power } })
        }
    }

    private let bench = Bench()
    private let settings: UpdateSettings
    private let old = AppVersionNumber("0.2.1")!, new = AppVersionNumber("0.2.2")!

    /// This test's own preferences, gone when it ends. On the Mac a suite known by name leaves an empty file in the shared
    /// folder even after its domain is removed, so there it is a path inside a temporary folder. Elsewhere the file goes
    /// too, and Foundation reads a path as three domains in one file: a removed value came back from the other two.
    private let folder = FileManager.default.temporaryDirectory.appending(path: "update-tests-" + UUID().uuidString)
    private let suite: String
    private let defaults: UserDefaults

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(AppKit)
        suite = folder.appending(path: "Versailles.UpdateModelTests").path
        #else
        suite = "Versailles.UpdateModelTests." + UUID().uuidString
        #endif
        defaults = try #require(UserDefaults(suiteName: suite))
        settings = UpdateSettings(defaults: defaults)
    }

    deinit {
        let own = UserDefaults(suiteName: suite)
        own?.removePersistentDomain(forName: suite)
        own?.synchronize()
        try? FileManager.default.removeItem(at: folder)
    }

    private func offer(_ version: String = "0.2.2", image: Bool = true) throws -> UpdateOffer {
        UpdateOffer(version: try #require(AppVersionNumber(version)), image: image ? .init(
            name: "a", url: URL(fileURLWithPath: "/a"), size: 1, digest: .sha256("a")) : nil)
    }

    private func model(canReplace: Bool = true, now: @escaping () -> Date = Date.init) -> UpdateModel {
        UpdateModel(current: old, canReplace: canReplace, settings: settings, work: bench.work(), now: now)
    }

    @Test func bringsANewVersionAndPutsItInWhenLeaving() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer }
        let model = model()
        await model.checkIfDue()
        #expect(model.phase == .ready(new) && bench.log == ["look", "bring"] && model.lastCheck != nil)
        #expect(model.installsOnLeaving)
        #expect(await model.install())
        #expect(bench.log == ["look", "bring", "install"], "it does not open again by itself")
        #expect(bench.state.withLock { $0.opensAgain } == false)
    }

    @Test func offMeansNoRequestAtAll() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer }
        let model = model()
        model.setAutomatic(false)
        model.start()
        #expect(!model.schedule.isRunning)
        await model.checkIfDue()
        #expect(bench.log.isEmpty && model.phase == .idle)
        // Asked for, it looks.
        await model.look(asked: true)
        #expect(model.phase == .ready(new) && !model.installsOnLeaving, "off, it only goes in with the click")
        model.setAutomatic(true)
        #expect(model.schedule.isRunning)
        model.setAutomatic(false)
        #expect(!model.schedule.isRunning && !settings.automatic)
    }

    @Test func looksOnceADay() async throws {
        var now = Date()
        let model = model(now: { now })
        await model.checkIfDue()
        await model.checkIfDue()
        #expect(bench.log == ["look"] && model.phase == .upToDate)
        now.addTimeInterval(86_400)
        await model.checkIfDue()
        #expect(bench.log == ["look", "look"])
    }

    @Test(arguments: ["0.2.1", "0.2.0", "0.1.9"])
    func neverGoesBack(version: String) async throws {
        let offer = try offer(version), new = new
        bench.state.withLock { $0.offer = offer; $0.ready = new }
        let model = model()
        await model.look(asked: true)
        #expect(model.phase == .upToDate && bench.log == ["look"])
        #expect(bench.state.withLock { $0.ready } == nil, "a version taken back is not put in")
    }

    /// Said in plain words, with the page: never insisted on.
    @Test func whatCannotBeDoneHereGoesToThePage() async throws {
        let whole = try offer(), bare = try offer(image: false), new = new
        bench.state.withLock { $0.offer = whole }
        let stuck = model(canReplace: false)
        await stuck.look(asked: true)
        #expect(stuck.phase == .available(new) && bench.log == ["look"])
        bench.state.withLock { $0.offer = bare }
        let noImage = model()
        await noImage.look(asked: true)
        #expect(noImage.phase == .available(new) && bench.log == ["look", "look"])
        bench.state.withLock { $0.offer = whole; $0.refused = new }
        let refused = model()
        await refused.look(asked: true)
        #expect(refused.phase == .available(new) && !bench.log.contains("bring"))
        bench.state.withLock { $0.refused = nil; $0.bringFails = UpdateRefusal.otherTeam }
        let broken = model()
        await broken.look(asked: true)
        #expect(broken.phase == .available(new) && !broken.installsOnLeaving)
        let unversioned = UpdateModel(current: nil, canReplace: false, settings: settings, work: bench.work())
        var page: URL?
        unversioned.openPage = { page = $0 }
        unversioned.start()
        unversioned.check()
        #expect(page == UpdateSource.releases && !unversioned.schedule.isRunning)
    }

    @Test func aVersionThatDidNotOpenIsSaidOnTheNextStart() {
        let new = new
        bench.state.withLock { $0.refused = new }
        let model = model()
        model.setAutomatic(false)
        model.start()
        #expect(model.phase == .available(new) && !model.installsOnLeaving && bench.log.isEmpty)
    }

    @Test func waitsForPowerAndNetwork() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer; $0.power = false }
        let model = model()
        await model.checkIfDue()
        #expect(model.phase == .waiting(new) && bench.log == ["look"])
        bench.state.withLock { $0.power = true; $0.bringFails = UpdateTransferError.networkNotForThis }
        await model.checkIfDue()
        #expect(model.phase == .waiting(new))
        bench.state.withLock { $0.bringFails = nil }
        await model.checkIfDue()
        #expect(model.phase == .ready(new))
    }

    @Test func aFailedLookIsOnlyToldToWhoAsked() async {
        bench.state.withLock { $0.offerFails = true }
        let model = model()
        await model.checkIfDue()
        #expect(model.phase == .idle && model.lastCheck == nil)
        await model.look(asked: true)
        #expect(model.phase == .failed)
    }

    @Test func aRestartWaitsForWhatIsGoingOn() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer }
        let model = model()
        var free = false, left = 0
        model.isFree = { free }
        model.leave = { left += 1 }
        model.restart()
        #expect(left == 0 && !model.restartsWhenFree, "nothing is ready yet")
        await model.look(asked: true)
        model.restart()
        #expect(left == 0 && model.restartsWhenFree)
        model.settled()
        #expect(left == 0)
        model.restart()
        #expect(!model.restartsWhenFree, "asked again, it gives up")
        free = true
        model.settled()
        #expect(left == 0, "it never restarts by itself")
        free = false
        model.restart()
        free = true
        model.settled()
        #expect(left == 1 && model.installsOnLeaving)
        #expect(await model.install())
        #expect(bench.log.suffix(2) == ["install", "follow"])
        #expect(bench.state.withLock { $0.opensAgain } == true)
    }

    /// Asked for one version, it does not restart by itself hours later for the next.
    @Test func aRestartIsOnlyForTheVersionItWasAskedFor() async throws {
        let offer = try offer(), next = try self.offer("0.2.3")
        bench.state.withLock { $0.offer = offer }
        let model = model()
        var free = false, left = 0
        model.isFree = { free }
        model.leave = { left += 1 }
        await model.look(asked: true)
        model.restart()
        bench.state.withLock { $0.offer = next; $0.power = false }
        await model.look(asked: false)
        free = true
        model.settled()
        bench.state.withLock { $0.power = true }
        await model.look(asked: false)
        model.settled()
        #expect(left == 0 && !model.restartsWhenFree && model.phase == .ready(next.version))
    }

    /// The request ended while it was looking again: the restart asked for is not left for the end of another one.
    @Test func aRestartAskedForSurvivesALook() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer }
        let model = model()
        var free = false, left = 0
        model.isFree = { free }
        model.leave = { left += 1 }
        await model.look(asked: true)
        model.restart()
        free = true
        await model.look(asked: false)
        #expect(left == 1 && !model.restartsWhenFree)
    }

    #if canImport(AppKit)
    /// Quitting waits for an answer that comes on the main queue: called from one of its turns, it would wait forever.
    ///
    /// Another test may be turning the run loop inside a turn of that queue, and then the queue is held by it, not by `quit`.
    /// This test only goes on once that turn is over, so it tries again. A `quit` that holds the queue holds it every time.
    @Test func quittingNeverHoldsTheMainQueue() async {
        var answered = false
        for _ in 0..<5 where !answered {
            answered = await withCheckedContinuation { done in
                AppReopening.quit {
                    let answer = OSAllocatedUnfairLock(initialState: false)
                    DispatchQueue.main.async { answer.withLock { $0 = true } }
                    let end = Date.now.addingTimeInterval(2)
                    while !answer.withLock({ $0 }), .now < end { RunLoop.main.run(mode: .default, before: .now + 0.05) }
                    done.resume(returning: answer.withLock { $0 })
                }
            }
        }
        #expect(answered)
    }
    #endif

    @Test func aRestartThatCannotBeDoneKeepsTheAppOpen() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer; $0.installFails = true }
        let model = model()
        model.leave = {}
        await model.look(asked: true)
        model.restart()
        #expect(await !model.install())
        #expect(model.phase == .available(new) && !model.installsOnLeaving && !bench.log.contains("follow"))
        // Leaving, though, always leaves.
        let leaving = self.model()
        await leaving.look(asked: true)
        #expect(await leaving.install())
    }

    @Test func tellsOnceForEachVersionAndOnlyWithRoom() async throws {
        let offer = try offer(), next = try self.offer("0.2.3")
        bench.state.withLock { $0.offer = offer }
        let model = model()
        var free = false, room = false, told: [String] = []
        model.isFree = { free }
        model.announce = { if room { told.append($0) }; return room }
        await model.look(asked: false)
        free = true
        model.settled()
        #expect(told.isEmpty && settings.announced == nil)
        room = true
        model.settled()
        model.settled()
        #expect(told == [UpdateText().notice(.ready(new))] && settings.announced == new)
        bench.state.withLock { $0.offer = next }
        await model.look(asked: false)
        #expect(told.count == 2)
    }

    @Test func saysOnceThatItWasUpdated() async throws {
        let old = old
        bench.state.withLock { $0.updated = old }
        let model = model()
        model.setAutomatic(false)
        var changes = 0
        model.changed = { changes += 1 }
        model.start()
        await pollWhile { model.updatedTo == nil }
        #expect(model.updatedTo == old && settings.updatedTo == old && changes == 1)
        // Off the Mac any test that saves its own preferences writes these too.
        defaults.synchronize()
        model.updateWasSeen()
        #expect(model.updatedTo == nil && settings.updatedTo == nil)
        #expect(self.model().updatedTo == nil)
    }

    @Test func aTestFeedFromOutsideTurnsUpdatesOff() {
        #expect(UpdateModel.live(arguments: ["Versailles", "--update-feed", "https://example.com/feed.json"]).current == nil)
        #expect(UpdateModel.live(arguments: ["Versailles", "--update-feed"]).current == nil)
    }

    #if canImport(AppKit)
    @Test func localFeedFlagWorksInDebugAndRelease() {
        #expect(UpdateModel.source(for: ["Versailles"]) == .gitHub)
        let local = UpdateModel.source(for: ["Versailles", "--update-feed", "/tmp/feed.json"])
        #expect(local?.isLocal == true && local?.feed == URL(fileURLWithPath: "/tmp/feed.json"))
        #expect(UpdateModel.source(for: ["Versailles", "--update-feed", "https://example.com/feed.json"]) == nil)
        #expect(UpdateModel.source(for: ["Versailles", "--update-feed"]) == nil)
    }
    #endif

    @Test func closedFromOutsideDoesNotInstall() async throws {
        let offer = try offer()
        bench.state.withLock { $0.offer = offer }
        let model = model()
        await model.look(asked: true)
        #expect(model.installsOnLeaving)
        model.closedFromOutside()
        #expect(!model.installsOnLeaving)
    }

    @Test func littleBatteryIsNotEnough() {
        func source(_ state: String, _ left: Int) -> [String: Any] {
            ["Power Source State": state, "Current Capacity": left, "Max Capacity": 100]
        }
        #expect(UpdatePower.isEnough([]) && UpdatePower.isEnough([source("AC Power", 5)]))
        #expect(UpdatePower.isEnough([source("Battery Power", 60)]) && !UpdatePower.isEnough([source("Battery Power", 12)]))
    }

    #if canImport(AppKit)
    @Test func aNoticeGivesWayToARequest() async throws {
        let overlay = NotchOverlay(reduceMotion: { true })
        #expect(overlay.showNotice("New version", "Versailles 0.2.2 is ready"))
        #expect(overlay.isPresenting && overlay.presentedDetail == "Versailles 0.2.2 is ready")
        #expect(!overlay.showNotice("New version", "other"))
        overlay.answerStepsAside()
        await pollWhile { overlay.isPresenting }
        await overlay.show(state: .thinking, detail: nil)
        #expect(!overlay.showNotice("New version", "other") && overlay.presentedState == .thinking)
        overlay.answerStepsAside()
        #expect(overlay.isPresenting, "only a notice gives way")
        await overlay.hide()
    }
    #endif

    @Test func theWordsAreShortInBothLanguages() {
        for (language, piece) in [("pt-BR", "Reiniciar e atualizar"), ("en-US", "Restart and Update")] {
            let text = UpdateText(preferredLanguages: [language])
            #expect(text.restart(new) .contains("0.2.2") && text.restart(new).hasSuffix(piece))
            #expect(text.automaticDetail.contains("GitHub"))
            let hour = text.status(.idle, restartsWhenFree: false, lastCheck: Date(timeIntervalSinceNow: -7_200))
            #expect(hour.contains("2"), "\(hour)")
        }
    }

    @Test func thePillNoticeNamesTheMenuEachSystemHas() throws {
        let version = try #require(AppVersionNumber("0.3.0"))
        let windowsPt = UpdateText(preferredLanguages: ["pt-BR"])
        #expect(windowsPt.notice(.ready(version), on: .windows)
            == "Versailles 0.3.0 está pronto. Atualize pelo menu do ícone perto do relógio")
        #expect(windowsPt.notice(.available(version), on: .windows)
            == "Versailles 0.3.0 disponível. Veja no menu do ícone perto do relógio")
        #expect(UpdateText(preferredLanguages: ["en-US"]).notice(.ready(version), on: .windows)
            == "Versailles 0.3.0 is ready. Update from the icon menu near the clock")
        #expect(UpdateText(preferredLanguages: ["en-US"]).notice(.available(version), on: .windows)
            == "Versailles 0.3.0 is available. See the icon menu near the clock")
        #expect(windowsPt.notice(.idle, on: .windows).isEmpty)
        #expect(windowsPt.notice(.ready(version), on: .mac)
            == "Versailles 0.3.0 está pronto. Atualize pelo menu")
        #expect(windowsPt.notice(.available(version), on: .mac)
            == "Versailles 0.3.0 disponível. Veja no menu")
        #expect(UpdateText(preferredLanguages: ["en-US"]).notice(.ready(version), on: .mac)
            == "Versailles 0.3.0 is ready. Update from the menu")
        #expect(UpdateText(preferredLanguages: ["en-US"]).notice(.available(version), on: .mac)
            == "Versailles 0.3.0 is available. See the menu")
    }

    // MARK: Pictures

    #if canImport(AppKit)
    /// Draws the page and the notice to `VERSAILLES_UPDATE_SNAPSHOTS`. Off otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_UPDATE_SNAPSHOTS"] != nil))
    func pictures() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_UPDATE_SNAPSHOTS"]))
        let language = SpokenMessages.isPortuguese() ? "pt" : "en"
        let whole = try offer(), bare = try offer(image: false)
        func draw(_ name: String, _ content: some View, size: CGSize) async throws {
            for dark in [false, true] {
                let view = content.environment(\.colorScheme, dark ? .dark : .light)
                    .background(dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                let host = NSHostingView(rootView: view)
                host.sizingOptions = []
                host.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: folder.appending(path: "\(name)-\(language)-\(dark ? "escuro" : "claro").png"))
                window.contentView = nil
            }
        }
        func page(_ model: UpdateModel) -> some View {
            GeneralSettingsView(updates: model).buttonStyle(SetupButtonStyle()).toggleStyle(SetupSwitch())
                .tint(Color.setupAccent).padding(24)
        }
        let size = CGSize(width: 816, height: 230)
        settings.lastCheck = Date(timeIntervalSinceNow: -7_200)
        try await draw("1-parado", page(model()), size: size)
        bench.state.withLock { $0.offer = whole }
        let ready = model()
        await ready.look(asked: true)
        try await draw("2-pronto", page(ready), size: size)
        ready.isFree = { false }
        ready.restart()
        try await draw("3-espera-o-pedido", page(ready), size: size)
        bench.state.withLock { $0.offer = bare; $0.ready = nil }
        let available = model()
        await available.look(asked: true)
        try await draw("4-so-pela-pagina", page(available), size: size)
        bench.state.withLock { $0.offer = whole; $0.power = false }
        let waiting = model()
        await waiting.look(asked: true)
        try await draw("5-espera-rede-e-bateria", page(waiting), size: size)

        let place = FileManager.default.temporaryDirectory.appending(path: "updates-" + UUID().uuidString)
        let shellSuite = place.appending(path: "shell").path
        defer {
            UserDefaults.standard.removePersistentDomain(forName: shellSuite)
            try? FileManager.default.removeItem(at: place)
        }
        let shell = ShellModel(
            permissions: FakePermissionsProvider(statuses: [:], requestResults: [:]),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Test", architecture: "arm64", physicalMemoryBytes: 8 << 30, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 26, minor: 0, patch: 0))),
            secrets: InMemorySecretStore(), transport: MockHTTPTransport(),
            factories: PlatformProviderFactories(
                makeJev: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                makeGeminiDecision: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                makeAppleSpeech: { entry in FakeSpeechToText(id: entry.id) }),
            shortcut: GlobalShortcut {}, store: ConfigurationStore(fileURL: place.appending(path: "providers.json")),
            progress: OnboardingStateStore(fileURL: place.appending(path: "onboarding.json")),
            defaults: try #require(UserDefaults(suiteName: shellSuite)),
            reopen: { false }, runDemo: { _ in .succeeded }, onMute: { _ in })
        await shell.load()
        shell.updates = ready
        ready.restart()
        let scene = SetupPresentation()
        scene.tab = .general
        for width in [864] {
            try await draw("6-janela", ShellView(model: shell, onboarding: false, scene: scene, close: {}),
                           size: CGSize(width: width, height: 554))
        }
        for (name, phase) in [("7-aviso-pronto", UpdateModel.Phase.ready(new)), ("8-aviso-pagina", .available(new))] {
            let words = UpdateText().notice(phase)
            let width = DobraLayout.messageWidth(words, controls: .none, least: 396)
            let motion = DobraMotion(start: CACurrentMediaTime() - 10, fromWidth: width, toWidth: width, opening: false,
                                     closing: false, reduced: true)
            try await draw(name, DobraPill(state: .idle, detail: words, title: UpdateText().noticeTitle, controls: .none, motion: motion, signals: PillSignals()),
                           size: CGSize(width: width + 96, height: 148))
        }
    }
    #endif
}
