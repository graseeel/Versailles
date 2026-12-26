import Foundation

/// The patterns of the answers worked out here, each compiled once.
///
/// `range(of:options:)` with `.regularExpression` keeps only a few compiled patterns. One reading tries more than that in turn,
/// so nearly every try compiled its pattern again, and a request is read at each new word heard. Every pattern used here is
/// written in the source, so what is kept has an end.
enum CompiledPatterns {
    /// Every access is under the lock, and a compiled expression never changes and may be used from any thread.
    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var expressions: [String: NSRegularExpression] = [:]

        func expression(_ pattern: String) -> NSRegularExpression? {
            lock.withLock {
                if let known = expressions[pattern] { return known }
                let new = try? NSRegularExpression(pattern: pattern)
                expressions[pattern] = new
                return new
            }
        }
    }

    private static let kept = Kept()

    static func expression(_ pattern: String) -> NSRegularExpression? { kept.expression(pattern) }
}

extension String {
    /// Whether `pattern` is somewhere in it.
    func has(pattern: String) -> Bool {
        CompiledPatterns.expression(pattern)?.firstMatch(in: self, range: NSRange(startIndex..., in: self)) != nil
    }

    /// With what `pattern` finds changed to `template`, where "$1" is its first group.
    func replacing(pattern: String, with template: String) -> String {
        CompiledPatterns.expression(pattern)?.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template) ?? self
    }
}
