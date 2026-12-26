import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// The tests of the voice that Settings and the welcome offer.
extension WindowsSessionAssembly {
    /// For the test in Settings: five seconds of the microphone, kept only until they are read.
    func hearMicrophone() async -> (level: Float, words: String?)? {
        let microphone = WindowsAudioInput()
        let end = Task {
            try? await Task.sleep(for: .seconds(5))
            await microphone.stop()
        }
        defer { end.cancel() }
        var heard: [AudioChunk] = []
        do {
            for try await chunk in try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) { heard.append(chunk) }
        } catch {
            return nil
        }
        guard let loudest = heard.map({ ChunkRMSLevel.level(of: $0) }).max() else { return nil }
        let words = try? await parakeetInUse()?.words(in: heard)
        return (loudest, words.flatMap { $0.isEmpty ? nil : $0 })
    }
}
