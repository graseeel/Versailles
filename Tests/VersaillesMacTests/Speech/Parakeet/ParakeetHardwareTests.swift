import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesProviders

private let parakeetHardwareEnabled = ProcessInfo.processInfo.environment["VERSAILLES_PARAKEET_REAL"] == "1"

private let environment = ProcessInfo.processInfo.environment
private let home = URL(fileURLWithPath: NSHomeDirectory())

/// Output goes to `~/versailles-data/<who runs>/parakeet/`; set `VERSAILLES_DATA_OWNER` to your name.
private let outputDirectory = home.appendingPathComponent("versailles-data/\(environment["VERSAILLES_DATA_OWNER"] ?? NSUserName())/parakeet")
/// Input WAVs are searched here, in order (read-only).
private let audioDirectories: [URL] = [
    environment["VERSAILLES_PARAKEET_AUDIO"].map { URL(fileURLWithPath: $0) },
    home.appendingPathComponent("versailles-data/lully/parakeet"),
    home.appendingPathComponent("versailles-data/dangeau/parakeet"),
].compactMap { $0 }
private let modelOverride: URL? = environment["VERSAILLES_PARAKEET_MODEL_DIR"].map { URL(fileURLWithPath: $0) }

private func audioURL(_ name: String) throws -> URL {
    for directory in audioDirectories {
        let url = directory.appendingPathComponent("\(name).wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
    }
    throw VersaillesError.invalidInput("Missing benchmark audio \(name).wav; searched \(audioDirectories.map(\.path))")
}

private func makeProvider(idleTimeout: Duration = .seconds(60)) -> ParakeetSpeechToTextProvider {
    ParakeetSpeechToTextProvider(modelManager: ParakeetModelManager(modelDirectory: modelOverride), idleTimeout: idleTimeout)
}

private let format16 = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

@Suite("Parakeet Ultra real model (requiresHardware)", .enabled(if: parakeetHardwareEnabled, "Set VERSAILLES_PARAKEET_REAL=1 and stage the verified model outside CI."), .serialized)
struct ParakeetHardwareTests {
    /// Small, synthetic sample (macOS `say` voices, 9 phrases): not a product-level WER estimate.
    @Test(.timeLimit(.minutes(10))) func portugueseBenchmarkAgainstApple() async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let fixtures = [
            ("abre-safari", "Abre o Safari"),
            ("clica-enviar", "Clica em enviar"),
            ("para", "Para"),
            ("versailles", "Versailles, abre o Safari e procura a documentação do projeto"),
            ("frase", "Bom dia, Gabriel. Esta é uma transcrição local em português do Brasil"),
            ("eddy-frase", "Bom dia, Gabriel. Esta é uma transcrição local em português do Brasil"),
            ("apps-numeros", "Versailles, abre o Safari e pesquisa a versão vinte e sete do macOS"),
            ("xcode-numeros", "Versailles, abre o Xcode, cria três arquivos e salva o projeto às quatorze horas e trinta minutos"),
            ("calculadora", "Versailles, abre a Calculadora e digita cento e vinte e cinco mais trinta e sete"),
            ("longo", "Versailles, abre o Safari. Clica em enviar. Bom dia, Gabriel. Esta é uma transcrição local em português do Brasil. Procura a documentação do projeto. Confere o resultado e depois fecha a janela. Para"),
        ]
        let provider = makeProvider()
        #expect(await ParakeetModelManager(modelDirectory: modelOverride).state == .ready)
        var report: [String] = ["name\tengine\tWER_raw\tWER_numbers\tlatency\ttext"]
        var totals: [String: (raw: Double, normalized: Double, count: Int)] = [:]
        func record(_ name: String, _ engine: String, _ reference: String, _ text: String, _ latency: Duration) {
            let raw = wordErrorRate(reference, text, normalizeNumbers: false)
            let normalized = wordErrorRate(reference, text, normalizeNumbers: true)
            report.append("\(name)\t\(engine)\t\(raw)\t\(normalized)\t\(latency)\t\(text)")
            if name != "longo" {
                let old = totals[engine] ?? (0, 0, 0)
                totals[engine] = (old.raw + raw, old.normalized + normalized, old.count + 1)
            }
        }
        for (name, reference) in fixtures {
            let samples = try wavSamples(audioURL(name))
            let session = try await provider.makeSession(locale: "pt-BR", format: format16)
            let collector = Task { () throws -> Transcript? in
                for try await transcript in session.transcripts where transcript.isFinal { return transcript }
                return nil
            }
            try await session.append(AudioChunk(format: format16, data: pcm16(samples), hostTimeNanos: 0))
            let start = ContinuousClock.now
            try await session.finishInput()
            let latency = start.duration(to: .now)
            let transcript = try await collector.value
            await session.cancel()
            record(name, "parakeet", reference, transcript?.text ?? "", latency)

            if #available(macOS 26, *) {
                let apple = AppleSpeechProvider()
                let appleSession = try await apple.makeSession(locale: "pt-BR", format: format16)
                let appleCollector = Task { () throws -> Transcript? in
                    for try await transcript in appleSession.transcripts where transcript.isFinal { return transcript }
                    return nil
                }
                try await appleSession.append(AudioChunk(format: format16, data: pcm16(samples), hostTimeNanos: 0))
                let appleStart = ContinuousClock.now
                try await appleSession.finishInput()
                let appleLatency = appleStart.duration(to: .now)
                let appleText = try await appleCollector.value?.text ?? ""
                await appleSession.cancel()
                record(name, "apple", reference, appleText, appleLatency)
            }
        }
        for (engine, total) in totals.sorted(by: { $0.key < $1.key }) {
            let n = Double(total.count)
            report.append("MEAN(short, n=\(total.count))\t\(engine)\t\(total.raw / n)\t\(total.normalized / n)")
        }
        let memory = MemorySnapshot.current()
        report.append("peakPhysFootprintBytes=\(memory.lifetimePeakFootprint)\tresidentNowBytes=\(memory.resident)")
        let output = report.joined(separator: "\n") + "\n"
        try output.write(to: outputDirectory.appendingPathComponent("benchmark.tsv"), atomically: true, encoding: .utf8)
        print(output)
    }

    /// Run in a fresh process (`--filter coldAndWarmMemory`); label with `VERSAILLES_PARAKEET_LABEL`
    /// (cold = first run on a new `VERSAILLES_PARAKEET_MODEL_DIR` copy, warm = repeat). Takes ~70 s.
    @Test(.timeLimit(.minutes(10))) func coldAndWarmMemory() async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let label = environment["VERSAILLES_PARAKEET_LABEL"] ?? "unlabeled"
        let provider = makeProvider(idleTimeout: .seconds(60))
        let before = MemorySnapshot.current()
        let samples = try wavSamples(audioURL(environment["VERSAILLES_PARAKEET_PHRASE"] ?? "versailles"))
        let session = try await provider.makeSession(locale: "pt-BR", format: format16)
        try await session.append(AudioChunk(format: format16, data: pcm16(samples), hostTimeNanos: 0))
        let start = ContinuousClock.now
        try await session.finishInput()
        let first = start.duration(to: .now)
        await session.cancel()
        let loaded = MemorySnapshot.current()
        try await Task.sleep(for: .seconds(64))  // idle timeout is 60 s
        let unloaded = MemorySnapshot.current()
        let line = "\(label)\tphrase=\(environment["VERSAILLES_PARAKEET_PHRASE"] ?? "versailles")\tfirstFinish=\(first)\tstart:\(before)\tloaded:\(loaded)\tafter64sIdle:\(unloaded)\n"
        let url = outputDirectory.appendingPathComponent("memory.tsv")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try (existing + line).write(to: url, atomically: true, encoding: .utf8)
        print(line)
        #expect(unloaded.resident < loaded.resident)
    }

    /// Latency of the 1st, 2nd and 3rd transcription in a fresh process. `VERSAILLES_PARAKEET_MODE=prepared`
    /// calls `prepareForListening` and waits 1.5 s (the person speaking) before each utterance ends,
    /// as the shortcut does; `plain` is the old behaviour. Latency = `finishInput()` until the final.
    @Test(.timeLimit(.minutes(10))) func firstSecondThirdLatency() async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let mode = environment["VERSAILLES_PARAKEET_MODE"] ?? "plain"
        let label = environment["VERSAILLES_PARAKEET_LABEL"] ?? "unlabeled"
        let provider = makeProvider()
        let samples = try wavSamples(audioURL(environment["VERSAILLES_PARAKEET_PHRASE"] ?? "abre-safari"))
        var latencies: [String] = []
        for _ in 0..<3 {
            let started = ContinuousClock.now
            if mode == "prepared" {
                async let prepared: Void = provider.prepareForListening(locale: "pt-BR")
                try await Task.sleep(for: .milliseconds(1500))
                await prepared
            }
            let session = try await provider.makeSession(locale: "pt-BR", format: format16)
            try await session.append(AudioChunk(format: format16, data: pcm16(samples), hostTimeNanos: 0))
            let finish = ContinuousClock.now
            try await session.finishInput()
            latencies.append("\(finish.duration(to: .now))")
            await session.cancel()
            _ = started
        }
        let line = "\(label)\tmode=\(mode)\tlatencies=\(latencies.joined(separator: " | "))\n"
        let url = outputDirectory.appendingPathComponent("latency-bourdon.tsv")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try (existing + line).write(to: url, atomically: true, encoding: .utf8)
        print(line)
    }

    /// Apple Speech `makeSession` time (the analyzer prepare) with and without `prepareForListening`.
    @Test(.timeLimit(.minutes(5))) func appleSessionStartLatency() async throws {
        guard #available(macOS 26, *) else { return }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let mode = environment["VERSAILLES_PARAKEET_MODE"] ?? "plain"
        let apple = AppleSpeechProvider()
        var times: [String] = []
        if mode == "prepared" {
            let t = ContinuousClock.now
            await apple.prepareForListening(locale: "pt-BR")
            times.append("prepare=\(t.duration(to: .now))")
        }
        for _ in 0..<3 {
            let t = ContinuousClock.now
            let session = try await apple.makeSession(locale: "pt-BR", format: format16)
            times.append("\(t.duration(to: .now))")
            await session.cancel()
        }
        let line = "apple\tmode=\(mode)\tmakeSession=\(times.joined(separator: " | "))\n"
        let url = outputDirectory.appendingPathComponent("latency-bourdon.tsv")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try (existing + line).write(to: url, atomically: true, encoding: .utf8)
        print(line)
    }

    /// Cancels 50 ms after `finishInput()` starts. Cold (new process, empty CoreML cache) the load
    /// in flight cannot be interrupted, so the return time is bounded by one `MLModel.load`.
    @Test(.timeLimit(.minutes(10))) func cancelDuringLoadThenDuringWarmInference() async throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let provider = makeProvider()
        let label = environment["VERSAILLES_PARAKEET_LABEL"] ?? "unlabeled"
        var lines: [String] = []
        for (phase, name) in [("load-or-first", "longo"), ("warm-inference", "longo")] {
            let samples = try wavSamples(audioURL(name))
            let session = try await provider.makeSession(locale: "pt-BR", format: format16)
            try await session.append(AudioChunk(format: format16, data: pcm16(samples), hostTimeNanos: 0))
            let finishing = Task { try await session.finishInput() }
            try await Task.sleep(for: .milliseconds(50))
            let cancelledAt = ContinuousClock.now
            await session.cancel()
            try? await finishing.value
            lines.append("\(label)\t\(phase)\tcancelToReturn=\(cancelledAt.duration(to: .now))")
        }
        let output = lines.joined(separator: "\n") + "\n"
        let url = outputDirectory.appendingPathComponent("cancel.tsv")
        try ((try? String(contentsOf: url, encoding: .utf8)) ?? "").appending(output).write(to: url, atomically: true, encoding: .utf8)
        print(output)
    }

    /// The text read at the pause (now the final, when only silence follows) against a transcription of the whole
    /// recording, silence included (the final before): how many are identical, punctuation included, and what differs.
    /// Reads every WAV in `VERSAILLES_PARAKEET_AUDIO`, in real time. No threshold: it is a measurement.
    @Test(.enabled(if: environment["VERSAILLES_PARAKEET_AUDIO"] != nil), .timeLimit(.minutes(15)))
    func pauseTextAgainstTheWholeTranscription() async throws {
        let directory = try #require(audioDirectories.first)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let provider = makeProvider()
        try await provider.warmUp()
        var lines = ["name\tidentical\tpartials\tpause\twhole"]
        var identical = 0
        for file in files {
            let samples = try wavSamples(file)
            func run(paced: Bool) async throws -> [Transcript] {
                let session = try await provider.makeSession(locale: "pt-BR", format: format16)
                for start in stride(from: 0, to: samples.count, by: paced ? 1_600 : samples.count) {
                    let end = min(samples.count, start + (paced ? 1_600 : samples.count))
                    try await session.append(AudioChunk(format: format16, data: pcm16(Array(samples[start..<end])), hostTimeNanos: 0))
                    if paced { try await Task.sleep(for: .milliseconds(100)) }
                }
                try await session.finishInput()
                await session.cancel()
                var all: [Transcript] = []
                for try await transcript in session.transcripts { all.append(transcript) }
                return all
            }
            let live = try await run(paced: true)
            let whole = try await run(paced: false).last?.text ?? ""
            let pause = live.last { $0.endsSegment }?.text ?? ""
            if pause == whole { identical += 1 }
            lines.append("\(file.lastPathComponent)\t\(pause == whole)\t\(live.count { !$0.isFinal })\t\(pause)\t\(whole)")
        }
        lines.append("identical\t\(identical) of \(files.count)")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: outputDirectory.appendingPathComponent("pause-text.tsv"), atomically: true, encoding: .utf8)
        print(lines.joined(separator: "\n"))
    }
}

@Suite("Parakeet WER normalization")
struct ParakeetWERTests {
    @Test func numberWordsBecomeDigitsOnBothSides() {
        #expect(normalizedWords("a versão vinte e sete do macOS") == ["a", "versão", "27", "do", "macos"])
        #expect(normalizedWords("digita cento e vinte e cinco mais trinta e sete") == ["digita", "125", "mais", "37"])
        #expect(normalizedWords("às quatorze horas e trinta minutos") == ["às", "14", "horas", "e", "30", "minutos"])
        #expect(normalizedWords("cria três arquivos e salva") == ["cria", "3", "arquivos", "e", "salva"])
        #expect(normalizedWords("versão 27, 14 horas e 30 minutos") == ["versão", "27", "14", "horas", "e", "30", "minutos"])
    }

    @Test func werShowsRawAndNormalizedValues() {
        let reference = "digita cento e vinte e cinco mais trinta e sete"
        let hypothesis = "digita 125 mais 37"
        #expect(wordErrorRate(reference, hypothesis, normalizeNumbers: false) > 0.5)
        #expect(wordErrorRate(reference, hypothesis, normalizeNumbers: true) == 0)
        #expect(wordErrorRate("macOS", "Méquius", normalizeNumbers: true) == 1)
    }
}

struct MemorySnapshot: CustomStringConvertible {
    let resident: UInt64
    let footprint: UInt64
    let lifetimePeakFootprint: UInt64
    var description: String { "rss=\(resident),footprint=\(footprint),peakFootprint=\(lifetimePeakFootprint)" }

    /// `ri_lifetime_max_phys_footprint` is the process peak; `ri_resident_size` is the *current* RSS.
    static func current() -> MemorySnapshot {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return .init(resident: 0, footprint: 0, lifetimePeakFootprint: 0) }
        return .init(resident: info.ri_resident_size, footprint: info.ri_phys_footprint, lifetimePeakFootprint: info.ri_lifetime_max_phys_footprint)
    }
}

private func wavSamples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: output)
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

private func pcm16(_ samples: [Float]) -> Data {
    samples.reduce(into: Data()) { data, sample in
        var value = Int16(max(-1, min(1, sample)) * Float(Int16.max)).littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
}

private let unitWords: [String: Int] = [
    "zero": 0, "um": 1, "uma": 1, "dois": 2, "duas": 2, "três": 3, "tres": 3, "quatro": 4, "cinco": 5, "seis": 6, "sete": 7,
    "oito": 8, "nove": 9, "dez": 10, "onze": 11, "doze": 12, "treze": 13, "catorze": 14, "quatorze": 14, "quinze": 15,
    "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19,
]
private let tensWords: [String: Int] = ["vinte": 20, "trinta": 30, "quarenta": 40, "cinquenta": 50, "sessenta": 60, "setenta": 70, "oitenta": 80, "noventa": 90]
private let hundredsWords: [String: Int] = [
    "cem": 100, "cento": 100, "duzentos": 200, "trezentos": 300, "quatrocentos": 400, "quinhentos": 500,
    "seiscentos": 600, "setecentos": 700, "oitocentos": 800, "novecentos": 900,
]

/// Lower-cased words with Portuguese number words (0-999) replaced by digits. A connecting "e" is
/// absorbed only between two number words ("vinte e sete"), never in "horas e trinta".
func normalizedWords(_ text: String) -> [String] {
    let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    func value(_ word: String) -> Int? { unitWords[word] ?? tensWords[word] ?? hundredsWords[word] }
    var result: [String] = []
    var index = 0
    while index < words.count {
        guard var total = value(words[index]) else { result.append(words[index]); index += 1; continue }
        index += 1
        while index + 1 < words.count, words[index] == "e", let next = value(words[index + 1]),
            canContinue(total, next) {
            total += next
            index += 2
        }
        result.append(String(total))
    }
    return result

    func canContinue(_ total: Int, _ next: Int) -> Bool {
        let rest = total % 100
        if rest == 0 { return total >= 100 && next < 100 }  // cento e vinte
        if rest >= 20 && rest % 10 == 0 { return next > 0 && next < 10 }  // vinte e sete, cento e vinte e cinco
        return false
    }
}

func wordErrorRate(_ reference: String, _ hypothesis: String, normalizeNumbers: Bool = false) -> Double {
    func words(_ text: String) -> [String] {
        normalizeNumbers ? normalizedWords(text) : text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
    let a = words(reference)
    let b = words(hypothesis)
    var row = Array(0...b.count)
    for (i, left) in a.enumerated() {
        var next = [i + 1] + Array(repeating: 0, count: b.count)
        for (j, right) in b.enumerated() {
            next[j + 1] = min(next[j] + 1, row[j + 1] + 1, row[j] + (left == right ? 0 : 1))
        }
        row = next
    }
    return a.isEmpty ? 0 : Double(row[b.count]) / Double(a.count)
}
