import Foundation

/// When the pill says that calling by voice does not work: after a request, when the person is there and looking, and
/// once for each reason until it is solved. The menu and Ajustes say it all the time.
public struct NotListeningNotice: Sendable {
    private var requestEnded = false
    private var said: Set<WakeUnavailability> = []

    public init() {}

    public mutating func aRequestEnded() { requestEnded = true }

    /// The reason to say now, or nil. `isSolvingItself`: the model is being downloaded.
    public mutating func reason(_ reason: WakeUnavailability?, isSolvingItself: Bool) -> WakeUnavailability? {
        guard let reason else {
            said = []
            requestEnded = false
            return nil
        }
        // A microphone that went away is tried again in seconds, and a headset changing does that every day.
        guard requestEnded, !isSolvingItself, reason != .microphoneUnavailable, !said.contains(reason) else { return nil }
        return reason
    }

    public mutating func wasSaid(_ reason: WakeUnavailability) {
        said.insert(reason)
        requestEnded = false
    }
}
