import Darwin
import Foundation

/// What the system says a process used so far. Of a process of the same user; no permission.
struct Usage {
    private let taken = ContinuousClock.now
    var cpu = 0.0
    var idleWakeups = 0.0
    var interrupts = 0.0
    var instructions = 0.0
    var energy = 0.0
    var footprint = 0.0
    var peak = 0.0

    init?(of pid: pid_t) {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard result == 0 else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let toSeconds = Double(base.numer) / Double(base.denom) / 1e9
        cpu = Double(info.ri_user_time + info.ri_system_time) * toSeconds
        idleWakeups = Double(info.ri_pkg_idle_wkups)
        interrupts = Double(info.ri_interrupt_wkups)
        instructions = Double(info.ri_instructions)
        energy = Double(info.ri_energy_nj) / 1e9
        footprint = Double(info.ri_phys_footprint) / 1_048_576
        peak = Double(info.ri_lifetime_max_phys_footprint) / 1_048_576
    }

    /// One line: what was used per second since `start`, and the memory now.
    func line(since start: Usage) -> String {
        let seconds = (taken - start.taken) / .seconds(1)
        func rate(_ value: KeyPath<Usage, Double>) -> Double { (self[keyPath: value] - start[keyPath: value]) / seconds }
        return String(
            format: "seconds=%.1f cpu_ms_s=%.3f instr_M_s=%.3f wakeups_s=%.1f interrupts_s=%.1f energy_mW=%.3f footprint_MB=%.1f peak_MB=%.1f",
            seconds, rate(\.cpu) * 1_000, rate(\.instructions) / 1e6, rate(\.idleWakeups), rate(\.interrupts), rate(\.energy) * 1_000,
            footprint, peak)
    }
}

/// Counts what is allocated while it is on, with the hook `malloc` keeps for its own tools. It costs time: never while
/// the processor is measured.
enum Allocations {
    nonisolated(unsafe) private static var count: Int64 = 0
    nonisolated(unsafe) private static var bytes: Int64 = 0
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    nonisolated(unsafe) private static let slot = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?
        .assumingMemoryBound(to: Logger?.self)

    static func start() {
        (count, bytes) = (0, 0)
        slot?.pointee = { type, _, second, third, _, _ in
            // 2: allocated, 4: freed; both is a reallocation, and its size comes one argument later.
            guard type & 2 != 0 else { return }
            OSAtomicIncrement64(&Allocations.count)
            OSAtomicAdd64(Int64(type & 4 != 0 ? third : second), &Allocations.bytes)
        }
    }

    static func stop(after seconds: Double) -> String {
        guard let slot else { return "allocs_s=unknown" }
        slot.pointee = nil
        return String(format: "allocs_s=%.0f alloc_KB_s=%.1f", Double(count) / seconds, Double(bytes) / 1_024 / seconds)
    }
}
