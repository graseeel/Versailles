import Foundation

/// One stderr line per diagnostic (planner calls, blocked steps, interrupts).
/// Ids, times and tags only — never the person's words nor the screen.
enum WindowsTrace {
    static func log(_ line: String) {
        // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
        try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(line)\n".utf8))
    }
}
