import AppKit
import Foundation
import Observation
import VersaillesRuntime

/// New versions of the app: looks for them, brings them, and puts them in when the person says so or leaves.
@MainActor @Observable
public final class UpdateModel {
    public enum Phase: Equatable, Sendable {
        case idle, checking, upToDate, failed
        case downloading(AppVersionNumber)
        /// Published, and brought when there is a network and battery for it.
        case waiting(AppVersionNumber)
        /// Checked and on this Mac.
        case ready(AppVersionNumber)
        /// Only by hand, from the page: this copy cannot replace itself, or something about the new one did not check.
        case available(AppVersionNumber)
    }

    /// The work outside the screen.
    struct Work: Sendable {
        var offer: @Sendable () async throws -> UpdateOffer?
        /// Downloads and checks; afterwards `ready` gives its version.
        var bring: @Sendable (UpdateOffer) async throws -> Void
        var ready: @Sendable () async -> AppVersionNumber?
        var discard: @Sendable () async -> Void
        var refused: @Sendable () -> AppVersionNumber?
        var install: @Sendable (AppVersionNumber) async throws -> Void
        /// Opens the new version once this one leaves.
        var follow: @Sendable () -> Bool
        /// The new version is open: forgets the old one. Gives the version it came to, once.
        var confirm: @Sendable () async -> AppVersionNumber?
        var hasPower: @Sendable () -> Bool = { true }
    }

    public private(set) var phase = Phase.idle
    /// The person asked for the restart while something was going on.
    public private(set) var restartsWhenFree = false
    public private(set) var automatic: Bool
    public private(set) var lastCheck: Date?
    public private(set) var updatedTo: AppVersionNumber?

    public let current: AppVersionNumber?
    /// Whether the app may leave now: no request, no question and no listening going on.
    @ObservationIgnored public var isFree: () -> Bool = { true }
    /// Shows a short notice if the person is not in the middle of something; false when it did not.
    @ObservationIgnored public var announce: (String) -> Bool = { _ in false }
    @ObservationIgnored public var changed: () -> Void = {}
    @ObservationIgnored var leave: () -> Void = { AppReopening.quit() }
    @ObservationIgnored var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private let canReplace: Bool
    private let settings: UpdateSettings
    private let work: Work
    private let now: () -> Date
    @ObservationIgnored let schedule = UpdateSchedule()
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var restarting = false
    @ObservationIgnored private var systemIsLeaving = false
    @ObservationIgnored private var powerOff: (any NSObjectProtocol)?

    init(current: AppVersionNumber?, canReplace: Bool, settings: UpdateSettings, work: Work,
         now: @escaping () -> Date = Date.init) {
        (self.current, self.canReplace, self.settings, self.work, self.now) = (current, canReplace, settings, work, now)
        automatic = settings.automatic
        lastCheck = settings.lastCheck
        updatedTo = settings.updatedTo
    }

    // MARK: Opening

    /// The app is open and working.
    public func start() {
        guard !started else { return }
        started = true
        powerOff = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemIsLeaving = true }
            }
        // It did not open here and the old one came back: said right away, without looking again.
        if let current, let refused = work.refused(), refused > current { set(.available(refused)) }
        Task { [work] in
            guard let version = await work.confirm() else { return }
            settings.updatedTo = version
            updatedTo = version
            changed()
        }
        arrange()
    }

    public func setAutomatic(_ on: Bool) {
        settings.automatic = on
        automatic = on
        if !on, case .downloading = phase { checking?.cancel() }
        if !on, phase == .checking { checking?.cancel() }
        arrange()
        changed()
    }

    private func arrange() {
        guard started, automatic, current != nil else { return schedule.stop() }
        schedule.start { [weak self] in await self?.checkIfDue() }
    }

    // MARK: Looking

    func checkIfDue() async {
        guard automatic else { return }
        if case .ready = phase { tellOnce() } else if phase == .idle, canReplace, let ready = await work.ready() { found(ready) }
        guard automatic, settings.isDue(at: now()) || isWaiting else { return }
        await look(asked: false)
    }

    /// The person asked: looks now, also with the automatic updates off.
    public func check() {
        guard current != nil else { return openPage(AppVersion.releases ?? UpdateSource.gitHub.feed) }
        Task { await look(asked: true) }
    }

    func look(asked: Bool) async {
        guard checking == nil, let current else { return }
        let before = phase
        let task = Task { await self.look(asked: asked, current: current, before: before) }
        checking = task
        await task.value
        checking = nil
    }

    private func look(asked: Bool, current: AppVersionNumber, before: Phase) async {
        set(.checking)
        let offer: UpdateOffer?
        do { offer = try await work.offer() } catch {
            return set(asked && !Task.isCancelled ? .failed : before)
        }
        settings.lastCheck = now()
        lastCheck = settings.lastCheck
        guard let offer, offer.version > current else {
            // Also when a version already brought was taken back.
            await work.discard()
            return set(.upToDate)
        }
        let version = offer.version
        guard canReplace, offer.image != nil, work.refused() != version else { return set(.available(version), told: true) }
        if await work.ready() == version { return found(version) }
        guard work.hasPower() else { return set(.waiting(version)) }
        set(.downloading(version))
        do {
            try await work.bring(offer)
            found(version)
        } catch UpdateTransferError.networkNotForThis {
            set(.waiting(version))
        } catch {
            log("not brought", error)
            set(Task.isCancelled ? .idle : .available(version), told: !Task.isCancelled)
        }
    }

    /// Only which error: its text may have a path of this Mac.
    private func log(_ what: String, _ error: any Error) {
        let error = error as NSError
        ShortcutTrace.log("update \(what): \(error.domain) \(error.code)", category: "update")
    }

    private var isWaiting: Bool { if case .waiting = phase { true } else { false } }

    private func found(_ version: AppVersionNumber) { set(.ready(version), told: true) }

    private func set(_ next: Phase, told: Bool = false) {
        phase = next
        // Asked for the version that was ready, not for whatever comes later.
        switch next {
        case .checking, .ready: break
        default: restartsWhenFree = false
        }
        changed()
        if told { settled() }
    }

    /// One notice for each version, when there is room for it.
    private func tellOnce() {
        let version: AppVersionNumber
        switch phase {
        case let .ready(v), let .available(v): version = v
        default: return
        }
        guard automatic, settings.announced != version, isFree(), announce(UpdateText().notice(phase)) else { return }
        settings.announced = version
    }

    // MARK: Putting it in

    /// The person asked for it: now, or as soon as what is going on ends. Asked again meanwhile, it gives up.
    public func restart() {
        guard case .ready = phase else { return }
        guard isFree() else {
            restartsWhenFree.toggle()
            return changed()
        }
        restartsWhenFree = false
        restarting = true
        leave()
    }

    /// Something ended: a request, a question, a notice.
    public func settled() {
        if restartsWhenFree, isFree() { return restart() }
        tellOnce()
    }

    /// Whether leaving the app now first puts the new version in.
    public var installsOnLeaving: Bool {
        guard case .ready = phase else { return false }
        return restarting || (automatic && !systemIsLeaving)
    }

    /// True when the app may go. False when it was a restart that could not be done: the app stays as it was.
    public func install() async -> Bool {
        guard case let .ready(version) = phase else { return true }
        let opensAgain = restarting
        restarting = false
        do {
            try await work.install(version)
        } catch {
            log("not installed", error)
            set(.available(version))
            return !opensAgain
        }
        // Installed all the same: without it, the person opens the new version by hand.
        if opensAgain, !work.follow() { ShortcutTrace.log("update installed; could not open it", category: "update") }
        return true
    }

    // MARK: Reading

    public func openChanges(of version: AppVersionNumber) { openPage(UpdateSource.page(of: version)) }

    /// The menu said it once.
    public func updateWasSeen() {
        guard updatedTo != nil else { return }
        settings.updatedTo = nil
        updatedTo = nil
        changed()
    }
}

extension UpdateModel {
    /// The one of the app. `arguments` may bring a feed of this Mac, to try an update before publishing it.
    public static func live(arguments: [String] = CommandLine.arguments) -> UpdateModel {
        var source: UpdateSource? = .gitHub
        if let index = arguments.firstIndex(of: "--update-feed") {
            source = arguments.indices.contains(index + 1) ? UpdateSource(localFeed: arguments[index + 1]) : nil
        }
        let app = Bundle.main.bundleURL
        let identity = AppIdentity.running()
        let current = source == nil ? nil : AppVersionNumber(AppVersion.current)
        return UpdateModel(
            current: current, canReplace: identity?.team != nil && UpdateInstaller.canReplace(app), settings: UpdateSettings(),
            work: .live(app: app, current: current, identity: identity, source: source ?? .gitHub, folder: .standard))
    }
}

extension UpdateModel.Work {
    static func live(app: URL, current: AppVersionNumber?, identity: AppIdentity?, source: UpdateSource,
                     folder: UpdateFolder) -> Self {
        let transfer = UpdateTransfer(source: source)
        let signature = identity.map(AppSignature.init)
        let installer = signature.flatMap { signature in
            current.map { UpdateInstaller(folder: folder, signature: signature, current: $0) }
        }
        return Self(
            offer: { try await transfer.offer() },
            bring: { offer in
                guard let installer, let signature, let image = offer.image else { throw UpdateRefusal.unreadable }
                folder.clean()
                let temporary = try folder.temporary()
                defer { UpdateFolder.remove(temporary) }
                let file = temporary.appending(path: "image.dmg")
                try await transfer.download(image, to: file)
                try await detached {
                    try signature.checkImage(file)
                    try installer.prepare(file, version: offer.version)
                }
            },
            ready: { try? await detached { installer?.readyVersion() } },
            discard: { try? await detached { folder.discardReady() } },
            refused: { folder.refused },
            install: { version in
                guard let installer, let current else { throw UpdateRefusal.unreadable }
                try await detached(.userInitiated) { try installer.install(version, over: app, from: current) }
            },
            follow: { folder.exchange.map(UpdateHandoff.startFollowing) ?? false },
            confirm: {
                try? await detached { () -> AppVersionNumber? in
                    guard let exchange = folder.exchange, let installer, exchange.to == current?.description else { return nil }
                    installer.confirm(exchange)
                    return current
                }
            },
            hasPower: { UpdatePower.isEnough() })
    }

    /// Files and signatures, away from the main thread.
    private static func detached<T: Sendable>(_ priority: TaskPriority = .background,
                                              _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: priority, operation: work).value
    }
}
