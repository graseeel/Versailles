import Foundation

/// A published version: three numbers, compared as numbers (0.2.10 is newer than 0.2.9). Anything else, such as a
/// preview ("0.3.0-beta"), is not a version the app updates to.
public struct AppVersionNumber: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major, minor, patch: Int

    /// Takes the version alone or the tag of its release ("v0.2.1").
    public init?(_ text: String) {
        let parts = (text.hasPrefix("v") ? text.dropFirst() : text[...])
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard (1...6).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        guard numbers.count == 3 else { return nil }
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: Self, b: Self) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}
