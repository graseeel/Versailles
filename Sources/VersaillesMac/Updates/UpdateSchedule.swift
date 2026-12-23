import Foundation
import IOKit.ps

/// When to look for a new version: a little after opening, and then once a day. The system picks the moment; between
/// them nothing of this runs.
@MainActor
final class UpdateSchedule {
    static let afterOpening: TimeInterval = 3 * 60
    static let daily: TimeInterval = 24 * 60 * 60

    private var activities: [NSBackgroundActivityScheduler] = []

    var isRunning: Bool { !activities.isEmpty }

    func start(_ work: @escaping @MainActor () async -> Void) {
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
    }

    func stop() {
        activities.forEach { $0.invalidate() }
        activities = []
    }
}

enum UpdatePower {
    static let least = 0.2

    /// Plugged in, or with battery to spare and out of Low Power Mode.
    static func isEnough() -> Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return true }
        return isEnough(sources.compactMap { IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any] })
    }

    static func isEnough(_ sources: [[String: Any]]) -> Bool {
        !sources.contains { source in
            guard source[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  let left = (source[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
                  let full = (source[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue, full > 0 else { return false }
            return left / full < least
        }
    }
}
