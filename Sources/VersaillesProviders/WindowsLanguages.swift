#if os(Windows) || os(Linux)
import Foundation
import VersaillesCore

extension Locale {
    /// See `windowsLanguages`.
    public static var preferredLanguages: [String] { windowsLanguages }
}
#endif
