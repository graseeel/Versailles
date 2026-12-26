// PORT: the arithmetic is in C here (`CWinNative/linux/name_sound.c`), until Linux uses `VersaillesMac/Audio/SoundOfTheName.swift`.
import CWinNative
import Foundation
import VersaillesPlatform
import VersaillesRuntime

/// The Mac's small network that knows the sound of "Versailles", and no words (`docs/pesquisa/som-do-nome.md`), with the same
/// weights and the arithmetic in `name_sound.c`. In memory only between ``load()`` and ``unload()``.
final class SoundOfTheName: NameSoundScoring, @unchecked Sendable {
    /// Of the weights the limits of `NameInTheSound` were measured with: others might hear the name in everything.
    static let digest = "ecb1ef7e286337cc3f0cd47cfd2880815f6235f5c6d58f0e3f5fdae417ee73da"

    private let file: URL
    private let lock = NSLock()
    private var network: UnsafeMutableRawPointer?

    init(file: URL) { self.file = file }
    deinit { versailles_win_name_sound_unload(network) }

    /// Beside the program, where the installer puts it. Nil without it: only the words count then.
    static func inTheApp(_ program: URL? = Bundle.main.executableURL) -> SoundOfTheName? {
        let folder = ProcessInfo.processInfo.environment["VERSAILLES_RESOURCES"].map { URL(fileURLWithPath: $0) } ?? program?.deletingLastPathComponent()
        guard let file = folder?.appendingPathComponent("versailles.f16"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        return SoundOfTheName(file: file)
    }

    func load() -> Bool {
        lock.withLock {
            if network == nil, WindowsVoiceModels.sha256(file) == Self.digest, let data = try? Data(contentsOf: file) {
                network = data.withUnsafeBytes { versailles_win_name_sound_load($0.bindMemory(to: UInt8.self).baseAddress, data.count) }
            }
            return network != nil
        }
    }

    func unload() {
        lock.withLock {
            versailles_win_name_sound_unload(network)
            network = nil
        }
    }

    func score(_ window: [Float]) -> Float? {
        guard window.count == 24_000 else { return nil }
        let score = lock.withLock { network.map { versailles_win_name_sound_score($0, window) } }
        return score.flatMap { (0...1).contains($0) ? $0 : nil }
    }
}
