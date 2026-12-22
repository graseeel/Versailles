import Foundation

/// The processor time this process has used, for the log: what a phrase costs with the readings made during it.
enum ProcessCPU {
    static func milliseconds() -> Int { Int(Double(clock()) / Double(CLOCKS_PER_SEC) * 1_000) }
}
