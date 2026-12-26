import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Why the voice did not work, in the words of the pill. Nothing of what was said is in it.
public struct VoiceTrouble: Equatable, Sendable {
    public let why: String
    /// It is fixed where Windows has the microphone, and not in this app.
    public let isTheMicrophone: Bool

    public init(_ why: String, isTheMicrophone: Bool = false) { (self.why, self.isTheMicrophone) = (why, isTheMicrophone) }

    /// What keeps it from hearing, as far as can be told before the microphone opens: the first thing to fix. Nil when nothing is
    /// known to.
    /// `online`: the voice over the internet, as it is saved. `hasItsKey`: the key it needs is there.
    static func known(hasVoice: Bool, online: ConfiguredProvider?, hasItsKey: Bool, microphone: PermissionStatus,
                      languages: [String] = Locale.preferredLanguages) -> VoiceTrouble? {
        func say(_ problem: VoiceProblem) -> String { problem.message(preferredLanguages: languages, on: .windows) }
        guard hasVoice else {
            guard let online, online.enabled else { return VoiceTrouble(say(.noVoiceChosen)) }
            return VoiceTrouble(say(hasItsKey ? .preparationFailed : .providerKeyMissing(online.displayName ?? online.type.defaultDisplayName)))
        }
        switch microphone {
        case .granted, .notDetermined: return nil
        case .denied, .restricted: return VoiceTrouble(say(.permissionMissing(.microphone)), isTheMicrophone: true)
        case .unknown:
            return VoiceTrouble(appText("Nenhum microfone encontrado. Conecte um e tente de novo.", "No microphone found. Connect one and try again.",
                                        preferredLanguages: languages), isTheMicrophone: true)
        }
    }
}

/// The last one. The pill is gone in seconds; Settings says it again, until the voice works or something about it changes. It ends
/// with the app.
public final class LastVoiceTrouble: @unchecked Sendable {
    private let lock = NSLock()
    private var last: VoiceTrouble?, changes = 0

    public init() {}

    public var trouble: VoiceTrouble? { lock.withLock { last } }
    /// The number it answers says later if nothing changed since (`isStill`).
    @discardableResult public func keep(_ trouble: VoiceTrouble) -> Int { change(to: trouble) }
    public func forget() { change(to: nil) }
    func isStill(_ number: Int) -> Bool { lock.withLock { changes == number } }

    @discardableResult private func change(to trouble: VoiceTrouble?) -> Int {
        lock.withLock {
            (last, changes) = (trouble, changes + 1)
            return changes
        }
    }
}
