import Foundation

/// A value behind a lock, for the tests that also run on Linux, where `OSAllocatedUnfairLock` does not exist.
final class PortableLock<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(initialState: Value) { value = initialState }

    func withLock<T: Sendable>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
