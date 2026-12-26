import Foundation
#if os(macOS)
import IOKit.ps
#elseif os(Windows)
import CWinNative
#endif

/// When to look for a new version: a little after opening, and then once a day. The system picks the moment; between
/// them nothing of this runs.
@MainActor
final class UpdateSchedule {
    static let afterOpening: TimeInterval = 3 * 60
    static let daily: TimeInterval = 24 * 60 * 60

    #if os(macOS)
    private var activities: [NSBackgroundActivityScheduler] = []
    var isRunning: Bool { !activities.isEmpty }
    #else
    private var opening: Task<Void, Never>?
    var isRunning: Bool { opening != nil }
    #endif

    func start(_ work: @escaping @MainActor () async -> Void) {
        #if os(macOS)
        guard activities.isEmpty else { return }
        for repeats in [false, true] {
            let activity = NSBackgroundActivityScheduler(identifier: "dev.versailles.app.updates." + (repeats ? "daily" : "opening"))
            activity.repeats = repeats
            activity.interval = repeats ? Self.daily : Self.afterOpening
            activity.tolerance = repeats ? Self.daily / 4 : 60
            activity.qualityOfService = .background
            activity.schedule { finished in
                Task { @MainActor in
                    await work()
                    finished(.finished)
                }
            }
            activities.append(activity)
        }
        #else
        // One look a little after opening. After that, unlocking or the end of a request asks again: nothing stays running.
        guard opening == nil else { return }
        opening = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.afterOpening))
            guard !Task.isCancelled else { return }
            await work()
            opening = nil
        }
        #endif
    }

    func stop() {
        #if os(macOS)
        activities.forEach { $0.invalidate() }
        activities = []
        #else
        opening?.cancel()
        opening = nil
        #endif
    }
}

enum UpdatePower {
    static let least = 0.2

    /// Plugged in, or with battery to spare and out of Low Power Mode.
    static func isEnough() -> Bool {
        #if os(macOS)
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return true }
        return isEnough(sources.compactMap { IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any] })
        #elseif os(Windows)
        versailles_win_power_enough() == 1
        #else
        true
        #endif
    }

    static func isEnough(_ sources: [[String: Any]]) -> Bool {
        !sources.contains { source in
            guard source["Power Source State"] as? String == "Battery Power",
                  let left = (source["Current Capacity"] as? NSNumber)?.doubleValue,
                  let full = (source["Max Capacity"] as? NSNumber)?.doubleValue, full > 0 else { return false }
            return left / full < least
        }
    }
}
