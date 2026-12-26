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
        /// Checked and on this computer.
        case ready(AppVersionNumber)
        /// Only by hand, from the page: this copy cannot replace itself, or something about the new one did not check.
        case available(AppVersionNumber)
    }

    /// The work outside the screen.
    struct Work: Sendable {
        static let unavailable = Work(
            offer: { nil },
            bring: { _ in throw UpdateRefusal.unreadable },
            ready: { nil },
            discard: {},
            refused: { nil },
            install: { _, _ in throw UpdateRefusal.unreadable },
            follow: { false },
            confirm: { nil })

        var offer: @Sendable () async throws -> UpdateOffer?
        /// Downloads and checks; afterwards `ready` gives its version.
        var bring: @Sendable (UpdateOffer) async throws -> Void
        var ready: @Sendable () async throws -> AppVersionNumber?
        var discard: @Sendable () async throws -> Void
        var refused: @Sendable () -> AppVersionNumber?
        var install: @Sendable (AppVersionNumber, Bool) async throws -> Void
        /// Opens the new version once this one leaves.
        var follow: @Sendable () throws -> Bool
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
    /// Why the last brought (or put-in) version did not get in, in one word: the page says it in a sentence.
    public private(set) var lastRefusal: UpdateRefusal?

    public let current: AppVersionNumber?
    /// Whether the app may leave now: no request, no question and no listening going on.
    @ObservationIgnored public var isFree: () -> Bool = { true }
    /// Shows a short notice if the person is not in the middle of something; false when it did not.
    @ObservationIgnored public var announce: (String) -> Bool = { _ in false }
    @ObservationIgnored public var changed: () -> Void = {}
    @ObservationIgnored public var leave: () -> Void = { UpdateHost.leave() }
    @ObservationIgnored var openPage: (URL) -> Void = { UpdateHost.open($0) }

    #if os(Windows)
    public let canReplace: Bool
    #else
    private let canReplace: Bool
    #endif
    private let settings: UpdateSettings
    private let work: Work
    private let now: () -> Date
    @ObservationIgnored let schedule = UpdateSchedule()
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var restarting = false
    @ObservationIgnored private var systemIsLeaving = false
    @ObservationIgnored private var powerOff: AnyObject?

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
        powerOff = UpdateHost.whenTheSystemLeaves { [weak self] in self?.closedFromOutside() }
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

    public func checkIfDue() async {
        guard automatic else { return }
        do {
            if case .ready = phase { tellOnce() }
            else if phase == .idle, canReplace, let ready = try await work.ready() { found(ready) }
        } catch let refusal as UpdateRefusal {
            lastRefusal = refusal
            if let current { set(.available(current)) }
        } catch { log("not read", error) }
        guard automatic, settings.isDue(at: now()) || isWaiting else { return }
        await look(asked: false)
    }

    /// The person asked: looks now, also with the automatic updates off.
    public func check() {
        guard current != nil else { return openPage(UpdateSource.releases) }
        Task { await look(asked: true) }
    }

    public func look(asked: Bool) async {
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
            do { try await work.discard() } catch { log("not discarded", error) }
            return set(.upToDate)
        }
        let version = offer.version
        guard canReplace, offer.image != nil, work.refused() != version else { return set(.available(version), told: true) }
        do {
            if try await work.ready() == version { return found(version) }
        } catch let refusal as UpdateRefusal {
            lastRefusal = refusal
            return set(.available(version), told: true)
        } catch {
            log("not read", error)
            return set(.available(version), told: true)
        }
        guard work.hasPower() else { return set(.waiting(version)) }
        set(.downloading(version))
        do {
            try await work.bring(offer)
            found(version)
        } catch UpdateTransferError.networkNotForThis {
            set(.waiting(version))
        } catch let refusal as UpdateRefusal {
            lastRefusal = refusal
            log("not brought", refusal)
            set(Task.isCancelled ? .idle : .available(version), told: !Task.isCancelled)
        } catch {
            log("not brought", error)
            set(Task.isCancelled ? .idle : .available(version), told: !Task.isCancelled)
        }
    }

    /// Only which error: its text may have a path of this computer.
    private func log(_ what: String, _ error: any Error) {
        let error = error as NSError
        ShortcutTrace.log("update \(what): \(error.domain) \(error.code)", category: "update")
    }

    private var isWaiting: Bool { if case .waiting = phase { true } else { false } }

    private func found(_ version: AppVersionNumber) { set(.ready(version), told: true) }

    private func set(_ next: Phase, told: Bool = false) {
        phase = next
        switch next {
        case .ready, .upToDate: lastRefusal = nil
        default: break
        }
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

    /// It was not the person who asked for the app to leave: nothing is put in now.
    public func closedFromOutside() { systemIsLeaving = true }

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
            try await work.install(version, opensAgain)
        } catch let refusal as UpdateRefusal {
            lastRefusal = refusal
            log("not installed", refusal)
            set(.available(version))
            return !opensAgain
        } catch {
            log("not installed", error)
            set(.available(version))
            return !opensAgain
        }
        // Installed all the same: without it, the person opens the new version by hand.
        if opensAgain {
            do {
                if try !work.follow() { ShortcutTrace.log("update installed; could not open it", category: "update") }
            } catch { ShortcutTrace.log("update installed; could not open it", category: "update") }
        }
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
