import CWinNative
import Foundation
import Testing
import WinSDK
@testable import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesWindows

@Suite struct WindowsSpeechTextTests {
    @Test func splitsNaturalSentencesAndKeepsAbbreviationsAndDecimals() {
        #expect(WindowsSpeechText.splitSentences("Olá, mundo! Tudo bem? Abri o Bloco de Notas.") == [
            "Olá, mundo!",
            "Tudo bem?",
            "Abri o Bloco de Notas.",
        ])
        #expect(WindowsSpeechText.splitSentences("O Dr. Silva chegou às 10.5 horas. Ele disse que p.ex. está pronto.") == [
            "O Dr. Silva chegou às 10.5 horas.",
            "Ele disse que p.ex. está pronto.",
        ])
        #expect(WindowsSpeechText.splitSentences("Linha um\r\nLinha dois\n\nLinha três.") == [
            "Linha um",
            "Linha dois",
            "Linha três.",
        ])
        #expect(WindowsSpeechText.splitSentences("Versão 3.14 pronta!") == ["Versão 3.14 pronta!"])
        #expect(WindowsSpeechText.splitSentences("Aguarde... Pronto!") == ["Aguarde...", "Pronto!"])
        #expect(WindowsSpeechText.splitSentences("   \n  ").isEmpty)
        #expect(WindowsSpeechText.splitSentences("Ok") == ["Ok"])
    }
}

@Suite struct WindowsSpeechVoiceSelectionTests {
    private let voices = [
        WindowsSpeechVoice(language: "en-US", displayName: "Microsoft David", id: "id-david"),
        WindowsSpeechVoice(language: "en-GB", displayName: "Microsoft George", id: "id-george"),
        WindowsSpeechVoice(language: "pt-PT", displayName: "Microsoft Helia", id: "id-helia"),
    ]

    @Test func selectsByNameOrIdThenExactLocaleThenSameLanguageAndNeverFallsBackToAnotherLanguage() {
        #expect(WindowsSpeechVoice.select(from: voices, named: "microsoft george", locale: "pt-BR")?.id == "id-george")
        #expect(WindowsSpeechVoice.select(from: voices, named: "id-david", locale: "pt-BR")?.id == "id-david")
        #expect(WindowsSpeechVoice.select(from: voices, named: nil, locale: "en_GB")?.id == "id-george")
        #expect(WindowsSpeechVoice.select(from: voices, named: nil, locale: "pt-BR")?.id == "id-helia")
        #expect(WindowsSpeechVoice.select(from: voices, named: "Missing Voice", locale: "pt-BR")?.id == "id-helia")
        #expect(WindowsSpeechVoice.select(from: voices, named: nil, locale: "fr-FR") == nil)
        #expect(WindowsSpeechVoice.select(from: voices, named: nil, locale: "") == nil)
    }
}

@Suite struct WindowsTextToSpeechProviderTests {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        func add(_ value: String) { lock.withLock { events.append(value) } }
        var all: [String] { lock.withLock { events } }
    }

    @Test func streamsFirstSentenceWithoutSynthesizingSecondAndStopsOnCancel() async throws {
        let recorder = Recorder()
        let provider = WindowsTextToSpeechProvider { sentence, _, _, cancel in
            recorder.add("synth:\(sentence)")
            if cancel.isCancelled { return .cancelled }
            // 150 ms of 16 kHz mono audio -> 2 chunks (100 ms + 50 ms)
            return .audio(SynthesizedSpeechAudio(samples: [Int16](repeating: 100, count: 2400), sampleRate: 16_000, channels: 1))
        }

        let stream = provider.synthesize("First sentence. Second sentence. Third sentence.", voice: nil, locale: "en-US")
        var chunks = 0
        for try await chunk in stream {
            chunks += 1
            recorder.add("chunk:\(chunks):\(chunk.data.count)")
            if chunks == 1 {
                provider.stopAll()
            }
        }
        #expect(chunks == 1)
        #expect(recorder.all == ["synth:First sentence.", "chunk:1:3200"])
    }

    @Test func stopAllCancelsInFlightSynthesisImmediately() async throws {
        let entered = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)
        let provider = WindowsTextToSpeechProvider { _, _, _, cancel in
            entered.signal()
            let deadline = Date().addingTimeInterval(12)
            while !cancel.isCancelled && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if cancel.isCancelled {
                cancelled.signal()
                return .cancelled
            }
            return .audio(SynthesizedSpeechAudio(samples: [Int16](repeating: 10, count: 1600), sampleRate: 16_000, channels: 1))
        }
        let task = Task {
            var count = 0
            for try await _ in provider.synthesize("Wait. Second.", voice: nil, locale: "en-US") { count += 1 }
            return count
        }
        #expect(entered.wait(timeout: .now() + .seconds(10)) == .success)
        provider.stopAll()
        #expect(cancelled.wait(timeout: .now() + .seconds(10)) == .success)
        #expect(try await task.value == 0)
    }

    @Test func consumerBreakSkipsSubsequentSentences() async throws {
        let recorder = Recorder()
        let provider = WindowsTextToSpeechProvider { sentence, _, _, _ in
            recorder.add(sentence)
            return .audio(SynthesizedSpeechAudio(samples: [Int16](repeating: 10, count: 1600), sampleRate: 16_000, channels: 1))
        }
        for try await _ in provider.synthesize("One. Two. Three.", voice: nil, locale: "en-US") {
            break
        }
        #expect(recorder.all == ["One."])
    }

    @Test func noMatchingVoiceFinishesSilentlyWithoutError() async throws {
        let provider = WindowsTextToSpeechProvider { _, _, _, _ in .noVoice }
        var received = 0
        for try await _ in provider.synthesize("Olá, tudo bem?", voice: nil, locale: "pt-BR") {
            received += 1
        }
        #expect(received == 0)
    }

    @Test func nativeFailureThrowsSystemError() async {
        let provider = WindowsTextToSpeechProvider { _, _, _, _ in .failed(4) }
        do {
            for try await _ in provider.synthesize("Hello.", voice: nil, locale: "en-US") {}
            Issue.record("expected error")
        } catch let VersaillesError.system(operation, code) {
            #expect(operation == "tts.synthesize" && code == 4)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    #if os(Windows)
    @Test func liveWinRTSynthesizesToMemoryWithTimeToFirstChunkAndRefusesMissingLocale() async throws {
        let voices = WindowsSpeechVoice.installedVoices()
        guard let english = WindowsSpeechVoice.select(from: voices, named: nil, locale: "en-US") else {
            return
        }
        let provider = WindowsTextToSpeechProvider()
        let text = "Hello from Versailles. Your calculator is now open. Let me know if you need anything else."
        let clock = ContinuousClock()
        let start = clock.now
        var firstChunkTime: Duration?
        var totalBytes = 0
        var sampleRate = 0.0

        for try await chunk in provider.synthesize(text, voice: english.displayName, locale: "en-US") {
            if firstChunkTime == nil {
                firstChunkTime = start.duration(to: clock.now)
                sampleRate = chunk.format.sampleRate
            }
            totalBytes += chunk.data.count
        }
        let totalTime = start.duration(to: clock.now)
        #expect(firstChunkTime != nil)
        #expect(totalBytes > 0 && sampleRate > 0)
        #expect(totalTime >= (firstChunkTime ?? .zero))

        // Cancel right after first chunk on a multi-sentence reply.
        var cancelledChunks = 0
        for try await _ in provider.synthesize(text, voice: english.displayName, locale: "en-US") {
            cancelledChunks += 1
            if cancelledChunks == 1 { provider.stopAll() }
        }
        #expect(cancelledChunks == 1)

        // When no Portuguese voice is installed, never fall back to English: emit 0 chunks cleanly.
        if WindowsSpeechVoice.select(from: voices, named: nil, locale: "pt-BR") == nil {
            var ptChunks = 0
            for try await _ in provider.synthesize("Olá, tudo bem?", voice: nil, locale: "pt-BR") {
                ptChunks += 1
            }
            #expect(ptChunks == 0)
        }
    }
    #endif
}

#if os(Windows)
@Suite(.serialized)
struct WindowsSpeechAsyncLifetimeTests: @unchecked Sendable {
    private final class WarmState: @unchecked Sendable {
        let lock = NSLock()
        var processHandles: UInt32?
    }

    private static let warmState = WarmState()

    private struct CancelBox: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer
    }

    private struct Resources {
        var processHandles: UInt32
        var asyncEvents: UInt32
    }

    private func resources() -> Resources {
        var count: UInt32 = 0
        let ok = GetProcessHandleCount(GetCurrentProcess(), &count)
        #expect(ok)
        return Resources(processHandles: count, asyncEvents: versailles_win_tts_live_async_events())
    }

    private static func synthesize(_ text: String, voice: String, cancel: UnsafeMutableRawPointer?) -> Int32 {
        var samples: UnsafeMutablePointer<Int16>?
        var count = 0
        var rate: Int32 = 0
        var channels: Int32 = 0
        let status = text.withCString { textPointer in
            voice.withCString { voicePointer in
                "en-US".withCString { localePointer in
                    versailles_win_tts_synthesize(textPointer, voicePointer, localePointer, cancel,
                                                  &samples, &count, &rate, &channels)
                }
            }
        }
        if let samples { versailles_win_free(samples) }
        return status
    }

    @Test(arguments: [1, 2])
    func cancellationReleasesTheCompletionEventAndTheNextReplyFinishes(phase: Int32) async throws {
        let voices = WindowsSpeechVoice.installedVoices()
        let voice = try #require(WindowsSpeechVoice.select(from: voices, named: nil, locale: "en-US"))
        versailles_win_tts_test_release()
        let before = resources()
        let cancel = CancelBox(raw: try #require(versailles_win_tts_cancel_create()))
        defer {
            versailles_win_tts_test_release()
            versailles_win_tts_cancel_destroy(cancel.raw)
        }

        let text = "A short invented reply for the cancellation lifetime test."
        let task = Task.detached { Self.synthesize(text, voice: voice.displayName, cancel: cancel.raw) }
        let held = versailles_win_tts_test_hold(phase, 10_000)
        #expect(held == 1, "the selected phase was not reached")
        versailles_win_tts_cancel_signal(cancel.raw)
        let status = await withTaskGroup(of: Int32?.self) { group -> Int32? in
            group.addTask { () -> Int32? in await task.value }
            group.addTask { () -> Int32? in
                try? await Task.sleep(for: .seconds(15))
                return nil
            }
            guard let first = await group.next() else { return nil }
            group.cancelAll()
            return first
        }
        #expect(status.map { $0 == Int32(VERSAILLES_WIN_TTS_CANCELLED) } == true)

        // Let the late completion/read finish after the waiter has gone away.
        versailles_win_tts_test_release()
        for _ in 0..<100 where resources().asyncEvents != before.asyncEvents {
            try await Task.sleep(for: .milliseconds(20))
        }
        let next = Task.detached { Self.synthesize("The next reply finishes.", voice: voice.displayName, cancel: nil) }
        #expect(await next.value == VERSAILLES_WIN_TTS_OK)

        for _ in 0..<100 where resources().asyncEvents != before.asyncEvents {
            try await Task.sleep(for: .milliseconds(20))
        }
        let after = resources()
        // The first case initializes WinRT and the two reusable test gates.
        // From then on, an equivalent cancellation must not grow process handles.
        let warm = Self.warmState.lock.withLock { () -> UInt32 in
            if let processHandles = Self.warmState.processHandles { return processHandles }
            Self.warmState.processHandles = after.processHandles
            return after.processHandles
        }
        #expect(after.asyncEvents == before.asyncEvents)
        #expect(after.processHandles <= warm, "cancellation leaked process handles after warm-up")
    }
}
#endif

@Suite struct WindowsSpeechReplySettingsTests {
    @Test func spokenReplyProviderFollowsPrimaryAndKeepsSilentModeOnByDefault() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(SilentReplies.isOn(in: bench.defaults))
        #expect(await bench.settings.lines.contains(.text("tts.model", value: "", width: 150, hint: "tts-1")))
        #expect(await bench.settings.lines.contains(.text("tts.voice", value: "", width: 110, hint: "alloy")))

        await bench.take("tts.enabled\t1")
        let first = try #require(bench.speechReply)
        #expect(first.id.rawValue == "primary-tts" && first.enabled && first.priority == 1)
        #expect(first.model == "tts-1" && first.options["voice"] == "alloy")
        #expect(first.baseURL?.absoluteString == "https://api.quebragalho.dev/v1")
        #expect(first.secretRef?.name == "provider.quebragalho.apiKey")
        #expect(SilentReplies.isOn(in: bench.defaults), "turning on provider TTS never unmutes replies by itself")

        await bench.take("tts.model\ttts-1-hd", "tts.voice\tNova",
                         "provider.add\t", "provider.addKind:openAI\t",
                         "provider.new.title\tMeu Servidor", "provider.new.address\thttps://meu.exemplo/v1",
                         "provider.new.model\tmodelo-x", "provider.new.key\tchave-inventada-1234",
                         "provider.new.save\t", "provider.back\t", "provider.up:meu-servidor\t")
        let second = try #require(bench.speechReply)
        #expect(second.enabled && second.model == "tts-1-hd" && second.options["voice"] == "nova")
        #expect(second.baseURL?.absoluteString == "https://meu.exemplo/v1")
        #expect(second.secretRef?.name == "provider.meu-servidor.apiKey")

        await bench.take("tts.enabled\t0")
        #expect(bench.speechReply?.enabled == false)
        await bench.take("tts.enabled\t1")
        #expect(bench.speechReply == second)
    }

    @Test(arguments: [
        (nil, "Salve antes um provedor, na seção Provedores."),
        (ConfiguredProvider.claudeCodeSubscription(), "O Versailles não sabe mandar áudio para o seu provedor."),
    ]) func withoutLendingProviderReplyRowExplainsWhy(_ provider: ConfiguredProvider?, _ why: String) async throws {
        let bench = try Bench(saved: provider.map { [$0] })
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.row("Usar seu provedor para falar", why)))
        #expect(await !bench.settings.lines.contains { $0.id?.hasPrefix("tts.") == true })
        await bench.take("tts.enabled\t1")
        #expect(bench.speechReply == nil)
    }

    @Test func turningOffStopsEverySpeakerAndKeepsListenersIntact() async throws {
        func speaker(_ id: String, on: Bool = true) -> ConfiguredProvider {
            ConfiguredProvider(id: ProviderID(rawValue: id), type: .openAISpeech, capabilities: [.textToSpeech, .streamingOutput],
                               priority: 5, enabled: on, baseURL: URL(string: "https://voz.exemplo"), model: "tts-exemplo",
                               secretRef: SecretRef(name: "minha-chave"))
        }
        let listener = ConfiguredProvider(id: ProviderID(rawValue: "ouve"), type: .openAISpeech, capabilities: [.speechToText, .audioInput],
                                          priority: 5, enabled: true, model: "stt-exemplo")
        let bench = try Bench(saved: [.quebraGalho(), speaker("uma"), speaker("outra"), listener])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("tts.enabled\t0")
        #expect(try bench.store.load().providers.map(\.enabled) == [true, false, false, true])
        await bench.take("tts.enabled\t1")
        #expect(try bench.store.load().providers == [.quebraGalho(), speaker("uma"), speaker("outra", on: false), listener])
    }

    @Test func invalidReplyModelStaysInFieldForCorrection() async throws {
        let bench = try Bench(saved: [.quebraGalho()])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("tts.enabled\t1", "tts.model\tcom espaço")
        let why = SettingsLine.status(.bad, "Esse nome de modelo não é aceito. Use letras, números e . _ : / @ + -, sem espaços.")
        #expect(await bench.settings.lines.contains(.text("tts.model", value: "com espaço", width: 150, hint: "tts-1")))
        #expect(await bench.settings.lines.contains(why))
        #expect(bench.speechReply?.model == "tts-1")
        await bench.take("tts.model\t ")
        #expect(await bench.settings.lines.contains(.text("tts.model", value: "tts-1", width: 150, hint: "tts-1")))
        #expect(await !bench.settings.lines.contains(why))
        await bench.take("tts.voice\tvoz inválida")
        let badVoice = SettingsLine.status(.bad, "Esse nome de voz não é aceito. Use letras minúsculas, números e . _ -, sem espaços.")
        #expect(await bench.settings.lines.contains(.text("tts.voice", value: "voz inválida", width: 110, hint: "alloy")))
        #expect(await bench.settings.lines.contains(badVoice))
        #expect(bench.speechReply?.options["voice"] == "alloy")
        await bench.take("tts.voice\t ")
        #expect(await bench.settings.lines.contains(.text("tts.voice", value: "alloy", width: 110, hint: "alloy")))
        #expect(await !bench.settings.lines.contains(badVoice))
    }
}
