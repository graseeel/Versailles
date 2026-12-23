import Foundation

/// How loud somebody's voice arrives at the microphone, from the levels of a request said with the shortcut held.
///
/// The level its loudest 0.4 s stay above: the silence before and after, however long, does not lower it, and neither does
/// a click raise it. That is what the voice gate compares, which wants a level to last (`WakeVoiceGate`).
struct HeldVoiceLevel: Sendable {
    private static let measured: Duration = .milliseconds(400)
    /// A minute and a half of buffers of 85 ms.
    private static let limit = 1_024
    private var heard: [(level: Float, duration: Duration)] = []

    mutating func hear(_ level: Float, for duration: Duration) {
        guard level.isFinite, level > 0, duration > .zero, heard.count < Self.limit else { return }
        heard.append((level, duration))
    }

    /// Nil when too little was heard to tell.
    var level: Float? {
        var total = Duration.zero
        for (level, duration) in heard.sorted(by: { $0.level > $1.level }) {
            total += duration
            if total >= Self.measured { return level }
        }
        return nil
    }
}
