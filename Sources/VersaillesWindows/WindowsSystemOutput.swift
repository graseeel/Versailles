import Foundation
import CWinNative

/// Where this computer's sound comes out, as far as the microphone is concerned.
enum WindowsSystemOutput {
    static func current() -> SystemOutput? {
        var raw = versailles_win_output()
        guard versailles_win_output_current(&raw) != 0 else { return nil }
        return SystemOutput(
            device: raw.device,
            input: raw.input == 0 ? nil : raw.input,
            isHeadphones: raw.headphones != 0,
            gain: raw.gain >= 0 ? raw.gain : nil,
            isRunning: raw.running != 0,
            mayBeLate: raw.may_be_late != 0,
            isInside: false)
    }

    /// Calls `changed` on `queue` when the output, its volume or its mute is no longer what it was.
    static func watch(queue: DispatchQueue, changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let watch = OutputWatch(queue: queue, changed: changed)
        return { watch.cancel() }
    }
}

/// Polls the output while the filter is on. Cancelled when the last microphone closes.
private final class OutputWatch: @unchecked Sendable {
    private let timer: any DispatchSourceTimer
    private let last: OSAllocatedUnfairLock<SystemOutput?>

    init(queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        last = OSAllocatedUnfairLock(initialState: WindowsSystemOutput.current())
        timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
        timer.setEventHandler { [last] in
            let now = WindowsSystemOutput.current()
            let before = last.withLock { value -> SystemOutput? in
                defer { value = now }
                return value
            }
            if now != before { changed() }
        }
        timer.resume()
    }

    func cancel() { timer.cancel() }
}
