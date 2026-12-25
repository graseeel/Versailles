import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// V27: a second local recognizer reads the same sound when the first words are not a clear order.
/// There is a pair only with two different models already on this computer; with one, nothing changes and nothing is loaded.
enum WindowsSecondHearing {
    /// The installed model that is not the one in use. Nil with fewer than two: a second reading of the same model helps nobody.
    static func otherModel(installed: [WindowsVoiceModel], inUse: WindowsVoiceModel?) -> WindowsVoiceModel? {
        guard let inUse else { return nil }
        var others: [String: WindowsVoiceModel] = [:]
        for model in installed where model.id != inUse.id { others[model.id] = model }
        return others.count == 1 ? others.values.first : nil
    }

    /// The chosen local provider with the other local model behind it. The reserve stays outside this pair: no audio goes
    /// to the internet for a second hearing. The other engine is made only when a session opens; `makeEngine` is injectable
    /// so the one-model case proves that none is opened.
    static func provider(first: any SpeechToTextProvider, firstModel: WindowsVoiceModel, installed: [WindowsVoiceModel],
                         fastPath: @escaping @Sendable () -> FastPathEngine?,
                         recentLine: @escaping @Sendable () -> String?,
                         makeEngine: @escaping @Sendable (_ model: WindowsVoiceModel) -> (any ParakeetTranscribing)?) -> any SpeechToTextProvider {
        guard let other = otherModel(installed: installed, inUse: firstModel) else { return first }
        return BackedSpeechToText(first, second: { locale, format in
            guard let second = makeEngine(other) else { return nil }
            let provider = WindowsOnDeviceParakeetProvider(inference: second, livePartials: false)
            return try await provider.makeSession(locale: locale, format: format)
        }, rules: .init(standsAlone: { transcript in
            guard let fastPath = fastPath() else { return true }
            let grammar = SecondHearing.Grammar(fastPath, locale: transcript.locale, line: recentLine())
            return SecondHearing.standsAlone(transcript.text, grammar: grammar)
        }, rescues: { second, first in
            guard let fastPath = fastPath() else { return false }
            let grammar = SecondHearing.Grammar(fastPath, locale: first.locale, line: recentLine())
            return SecondHearing.rescues(second.text, from: first.text, grammar: grammar,
                                         isAnotherLanguage: { HeardLanguage.isPlainlyAnother($0) })
        }), clock: ContinuousWakeClock(), decided: { outcome in
            // No words: only whose reading stood, whether the second came, and the times.
            WindowsTrace.log("second hearing: stood=\(outcome.stood.rawValue) waited=\(outcome.waited.inMilliseconds) ms"
                + " read=\(outcome.second != nil) heard=\(outcome.secondSound.inMilliseconds) ms")
        })
    }

    /// A pair whose first recognizer never leaves this computer either: what may hear with nobody having asked. The second one never does.
    struct OnlyHere: OnDeviceSpeechRecognizing {
        private let pair: any SpeechToTextProvider
        var id: ProviderID { pair.id }
        var kind: ProviderKind { pair.kind }
        var displayName: String { pair.displayName }
        var capabilities: Set<Capability> { pair.capabilities }

        init(_ first: WindowsOnDeviceParakeetProvider, pair: (any SpeechToTextProvider) -> any SpeechToTextProvider) { self.pair = pair(first) }

        func supportedLocales() async -> [String] { await pair.supportedLocales() }
        func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { try await pair.makeSession(locale: locale, format: format) }
    }
}

private extension Duration {
    var inMilliseconds: Int { Int(self / .milliseconds(1)) }
}
