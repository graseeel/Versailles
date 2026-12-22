import AVFAudio
import AVFoundation
import CoreMedia
import Foundation
import Speech

// SpeechSpike (Fase 1a): measures Apple Speech (SpeechAnalyzer +
// SpeechTranscriber) latency/accuracy against the 80 ms budget, plus the
// legacy SFSpeechRecognizer baseline and AVSpeechSynthesizer TTS latency.
// All output is JSONL on stdout; progress goes to stderr.

// MARK: - Utilities

func monoWallNanos() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
}

func jsonLine(_ dict: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    return String(data: data, encoding: .utf8)!
}

func emit(_ dict: [String: Any]) {
    print(jsonLine(dict))
    fflush(stdout)
}

func log(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

// Normalization for WER/CER: lowercase, strip punctuation, collapse spaces.
func normalize(_ s: String) -> String {
    let lower = s.lowercased()
    var cleaned = ""
    for ch in lower {
        if ch.isLetter || ch.isNumber || ch == " " {
            cleaned.append(ch)
        } else {
            cleaned.append(" ")
        }
    }
    return cleaned.split(separator: " ").joined(separator: " ")
}

func editDistance<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var prev = Array(0...b.count)
    var cur = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        cur[0] = i
        for j in 1...b.count {
            let cost = a[i - 1] == b[j - 1] ? 0 : 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        }
        swap(&prev, &cur)
    }
    return prev[b.count]
}

func wer(ref: String, hyp: String) -> Double {
    let r = normalize(ref).split(separator: " ").map(String.init)
    let h = normalize(hyp).split(separator: " ").map(String.init)
    guard !r.isEmpty else { return h.isEmpty ? 0 : 1 }
    return Double(editDistance(r, h)) / Double(r.count)
}

func cer(ref: String, hyp: String) -> Double {
    let r = Array(normalize(ref))
    let h = Array(normalize(hyp))
    guard !r.isEmpty else { return h.isEmpty ? 0 : 1 }
    return Double(editDistance(r, h)) / Double(r.count)
}

// MARK: - Reference corpus

struct RefUtterance: Decodable {
    let id: String
    let locale: String
    let voice: String
    let text: String
    let wav: String
}

func loadReference(from path: String) -> [RefUtterance] {
    let data = try! Data(contentsOf: URL(fileURLWithPath: path))
    return try! JSONDecoder().decode([RefUtterance].self, from: data)
}

// MARK: - probe

func runProbe() async {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    emit([
        "type": "probe",
        "macos": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
        "arch": "arm64",
        "sfspeech_authorization": String(describing: SFSpeechRecognizer.authorizationStatus()),
    ])
    let supported = await SpeechTranscriber.supportedLocales
    let installed = await SpeechTranscriber.installedLocales
    emit([
        "type": "probe",
        "supported_count": supported.count,
        "supported": supported.map { $0.identifier },
        "installed_count": installed.count,
        "installed": installed.map { $0.identifier },
        "ptBR_supported": supported.contains { $0.identifier == "pt_BR" },
        "ptBR_installed": installed.contains { $0.identifier == "pt_BR" },
        "enUS_supported": supported.contains { $0.identifier == "en_US" },
        "enUS_installed": installed.contains { $0.identifier == "en_US" },
        "transcriber_isAvailable": SpeechTranscriber.isAvailable,
    ])
    for locId in ["pt_BR", "en_US"] {
        let locale = Locale(identifier: locId)
        let t = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [t])
        emit([
            "type": "asset_status",
            "locale": locId,
            "status": String(describing: status),
        ])
        if let req = try? await AssetInventory.assetInstallationRequest(supporting: [t]) {
            let t0 = monoWallNanos()
            do {
                try await req.downloadAndInstall()
                let dt = Double(monoWallNanos() - t0) / 1e6
                emit(["type": "asset_install", "locale": locId, "ms": dt, "ok": true])
            } catch {
                emit(["type": "asset_install", "locale": locId, "ok": false, "error": String(describing: error)])
            }
            let status2 = await AssetInventory.status(forModules: [t])
            emit(["type": "asset_status_after", "locale": locId, "status": String(describing: status2)])
        } else {
            emit(["type": "asset_install", "locale": locId, "ok": true, "note": "no request needed (already installed)"])
        }
    }
    // Legacy recognizer availability (on-device only).
    for locId in ["pt-BR", "en-US"] {
        if let r = SFSpeechRecognizer(locale: Locale(identifier: locId)) {
            emit([
                "type": "legacy_recognizer",
                "locale": locId,
                "isAvailable": r.isAvailable,
                "supportsOnDeviceRecognition": r.supportsOnDeviceRecognition,
            ])
        } else {
            emit(["type": "legacy_recognizer", "locale": locId, "isAvailable": false, "supportsOnDeviceRecognition": false])
        }
    }
}

// MARK: - Analyzer streaming (realtime-pace and fast modes share this core)

struct StreamResult: Sendable {
    var firstVolatileMs: Double? = nil       // wall time from first chunk to first volatile (realtime) / processing lag
    var finalAfterEndMs: Double? = nil       // wall time from end-of-input to final result
    var volatileCount: Int = 0
    var partialLagMs: [Double] = []           // per-volatile: wall arrival - audio position fed
    var hypText: String = ""
    var error: String? = nil
    var prepareMs: Double = 0
    var feedMs: Double = 0                    // wall time spent feeding (excl. sleeps in realtime mode)
    var audioDurationS: Double = 0
    var finalizeMs: Double = 0                // finalizeAndFinishThroughEndOfInput duration
}

func chunkBuffers(from file: AVAudioFile, chunkMs: Double = 20) -> [AVAudioPCMBuffer] {
    let format = file.processingFormat
    let framesPerChunk = AVAudioFrameCount(format.sampleRate * chunkMs / 1000.0)
    var buffers: [AVAudioPCMBuffer] = []
    while true {
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesPerChunk) else { break }
        do { try file.read(into: buf) } catch { break } // eofErr at end of file
        if buf.frameLength == 0 { break }
        buffers.append(buf)
        if buf.frameLength < framesPerChunk { break }
    }
    return buffers
}

func runAnalyzerUtterance(wavPath: String, localeId: String, realtime: Bool) async -> StreamResult {
    var res = StreamResult()
    let url = URL(fileURLWithPath: wavPath)
    guard let file = try? AVAudioFile(forReading: url) else {
        res.error = "cannot open \(wavPath)"
        return res
    }
    res.audioDurationS = Double(file.length) / file.processingFormat.sampleRate
    let locale = Locale(identifier: localeId)
    let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)

    // Best format for the module at the file's sample rate. The gold standard
    // is AVAudioFile's processingFormat already in float32, so chunk buffers go
    // straight to the analyzer without a manual AVAudioConverter pass.
    let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
    let targetFormat = analyzerFormat ?? file.processingFormat

    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let tPrepare0 = monoWallNanos()
    do {
        try await analyzer.prepareToAnalyze(in: targetFormat)
    } catch {
        res.error = "prepareToAnalyze: \(error)"
        return res
    }
    res.prepareMs = Double(monoWallNanos() - tPrepare0) / 1e6

    // Collect results concurrently with feeding. Shared clock starts at the
    // beginning of feeding so partial lags are meaningful in realtime mode.
    final class ClockBox: @unchecked Sendable { var t0: UInt64 = 0 }
    let clock = ClockBox()
    let resultsTask = Task { () -> (firstMs: Double?, final: String, lags: [Double], count: Int, err: String?) in
        var first: Double? = nil
        var finalText = ""
        var lags: [Double] = []
        var count = 0
        do {
            for try await result in transcriber.results {
                let now = monoWallNanos()
                let elapsedMs = clock.t0 == 0 ? 0 : Double(now - clock.t0) / 1e6
                count += 1
                if !result.isFinal {
                    if first == nil { first = elapsedMs }
                    let endS = CMTimeGetSeconds(result.range.end)
                    lags.append(elapsedMs - endS * 1000.0)
                } else {
                    finalText = String(result.text.characters)
                }
            }
        } catch {
            return (first, finalText, lags, count, String(describing: error))
        }
        return (first, finalText, lags, count, nil)
    }

    // Feed chunks.
    let feedStart = monoWallNanos()
    clock.t0 = feedStart
    var fedAudioMs: Double = 0
    let sr = file.processingFormat.sampleRate
    // Throttle: in realtime mode, sleep so wall clock tracks audio clock.
    let paceStart = monoWallNanos()
    do {
        // Start analysis with an AsyncStream we control.
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(of: AnalyzerInput.self)
        // Note: SpeechAnalyzer.start(inputSequence:) expects an AsyncSequence;
        // we push via the stream continuation from a producer task.
        let startTask = Task {
            try await analyzer.start(inputSequence: stream)
        }
        // Small delay so start() is engaged before feeding.
        try await Task.sleep(nanoseconds: 5_000_000)
        // Interleaved read -> convert -> feed, exactly as in the validated
        // minimal repro: the converter's input block always returns the
        // current chunk with .haveData (no end-of-stream mid-file).
        let audioConverter: AVAudioConverter? = (targetFormat != file.processingFormat)
            ? AVAudioConverter(from: file.processingFormat, to: targetFormat) : nil
        let chunkFrames = AVAudioFrameCount(sr * 0.02) // 20 ms
        while true {
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames) else { break }
            do { try file.read(into: buf) } catch { break }
            if buf.frameLength == 0 { break }
            let chunkDurMs = Double(buf.frameLength) / sr * 1000.0
            if let conv = audioConverter {
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkFrames * 2) else { continue }
                var convErr: NSError? = nil
                _ = conv.convert(to: outBuf, error: &convErr) { _, outStatus in
                    outStatus.pointee = .haveData
                    return buf
                }
                if outBuf.frameLength > 0 {
                    cont.yield(AnalyzerInput(buffer: outBuf))
                }
            } else {
                cont.yield(AnalyzerInput(buffer: buf))
            }
            fedAudioMs += chunkDurMs
            if realtime {
                let target = paceStart &+ UInt64(fedAudioMs * 1e6)
                let now = monoWallNanos()
                if target > now {
                    try await Task.sleep(nanoseconds: target - now)
                }
            }
            if buf.frameLength < chunkFrames { break }
        }
        cont.finish()
        // start() returns as soon as analysis begins on this SDK; awaiting it
        // is harmless and keeps the analysis alive until finalization.
        do { try await startTask.value } catch { log("start threw: \(error)") }
    } catch {
        res.error = "feed: \(error)"
        res.feedMs = Double(monoWallNanos() - feedStart) / 1e6
        return res
    }
    let feedEnd = monoWallNanos()
    res.feedMs = Double(feedEnd - feedStart) / 1e6

    // Finalize: measure from end-of-input to final result.
    let fin0 = monoWallNanos()
    do {
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    } catch {
        log("finalize threw: \(error)")
    }
    res.finalizeMs = Double(monoWallNanos() - fin0) / 1e6

    let collected = await resultsTask.value
    res.firstVolatileMs = collected.firstMs
    res.volatileCount = collected.count
    res.partialLagMs = collected.lags
    res.hypText = collected.final
    if res.finalAfterEndMs == nil {
        // Approximated by finalize duration (results stream drains during finalize).
        res.finalAfterEndMs = res.finalizeMs
    }
    if let e = collected.err { res.error = (res.error ?? "") + " results: \(e)" }
    return res
}

func runStreamMode(realtime: Bool, refPath: String, localeFilter: String?, outPath: String) async {
    let refs = loadReference(from: refPath)
    var lines: [String] = []
    for ref in refs {
        if let f = localeFilter, ref.locale != f { continue }
        let locId = ref.locale == "pt-BR" ? "pt_BR" : "en_US"
        let r = await runAnalyzerUtterance(wavPath: ref.wav, localeId: locId, realtime: realtime)
        let lagsSorted = r.partialLagMs.sorted()
        let p50lag = lagsSorted.isEmpty ? nil : lagsSorted[lagsSorted.count / 2]
        let rec: [String: Any] = [
            "type": realtime ? "stream_realtime" : "stream_fast",
            "id": ref.id,
            "locale": ref.locale,
            "voice": ref.voice,
            "ref": ref.text,
            "hyp": r.hypText,
            "wer": wer(ref: ref.text, hyp: r.hypText),
            "cer": cer(ref: ref.text, hyp: r.hypText),
            "audio_s": r.audioDurationS,
            "prepare_ms": r.prepareMs,
            "feed_ms": r.feedMs,
            "rtf": r.audioDurationS > 0 ? r.feedMs / 1000.0 / r.audioDurationS : 0,
            "first_volatile_ms": r.firstVolatileMs as Any,
            "volatile_count": r.volatileCount,
            "partial_lag_p50_ms": p50lag as Any,
            "final_after_end_ms": r.finalAfterEndMs as Any,
            "finalize_ms": r.finalizeMs,
            "error": r.error as Any,
        ]
        lines.append(jsonLine(rec))
        emit(rec)
    }
    try? lines.joined(separator: "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
}

// MARK: - Legacy baseline (SFSpeechRecognizer, on-device)

func runBaselineFile(wavPath: String) async -> (text: String, ms: Double, error: String?, first_ms: Double?) {
    let url = URL(fileURLWithPath: wavPath)
    guard let file = try? AVAudioFile(forReading: url) else { return ("", 0, "cannot open", nil) }
    return await withCheckedContinuation { cont in
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        let t0 = monoWallNanos()
        var firstMs: Double? = nil
        var finished = false
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "pt-BR"))
        guard let recognizer else {
            cont.resume(returning: ("", 0, "no recognizer", nil))
            return
        }
        // Schedule buffers.
        let reader = try! AVAudioFile(forReading: url)
        let fmt = reader.processingFormat
        let chunkFrames = AVAudioFrameCount(fmt.sampleRate * 0.1)
        while true {
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunkFrames) else { break }
            do { try reader.read(into: buf) } catch { break }
            if buf.frameLength == 0 { break }
            request.append(buf)
            if buf.frameLength < chunkFrames { break }
        }
        request.endAudio()
        _ = file // silence unused warning
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                if firstMs == nil { firstMs = Double(monoWallNanos() - t0) / 1e6 }
                if result.isFinal && !finished {
                    finished = true
                    let ms = Double(monoWallNanos() - t0) / 1e6
                    cont.resume(returning: (result.bestTranscription.formattedString, ms, nil, firstMs))
                }
            }
            if let error, !finished {
                finished = true
                let ms = Double(monoWallNanos() - t0) / 1e6
                cont.resume(returning: ("", ms, String(describing: error), firstMs))
            }
        }
        _ = task
    }
}

func runBaselineMode(refPath: String, outPath: String) async {
    let refs = loadReference(from: refPath)
    var lines: [String] = []
    for ref in refs {
        let r = await runBaselineFile(wavPath: ref.wav)
        let rec: [String: Any] = [
            "type": "baseline_legacy",
            "id": ref.id,
            "locale": ref.locale,
            "ref": ref.text,
            "hyp": r.text,
            "wer": wer(ref: ref.text, hyp: r.text),
            "cer": cer(ref: ref.text, hyp: r.text),
            "final_ms": r.ms,
            "first_ms": r.first_ms as Any,
            "error": r.error as Any,
        ]
        lines.append(jsonLine(rec))
        emit(rec)
    }
    try? lines.joined(separator: "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
}

// MARK: - TTS (AVSpeechSynthesizer, write to buffer, no speakers)

func runTTSMode() async {
    let locales = ["pt-BR", "en-US"]
    for locId in locales {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == locId }
        // Group by quality.
        let byQuality = Dictionary(grouping: voices) { $0.quality.rawValue }
        for (quality, vs) in byQuality.sorted(by: { $0.key < $1.key }) {
            guard let voice = vs.first else { continue }
            let synth = AVSpeechSynthesizer()
            let text = locId == "pt-BR" ? "Olá, o Versailles está pronto para ajudar." : "Hello, Versailles is ready to help."
            let utt = AVSpeechUtterance(string: text)
            utt.voice = voice
            // Measure time to first buffer callback using write(_:toBufferCallback:).
            final class Box: @unchecked Sendable {
                var firstMs: Double? = nil
                var buffers = 0
                var done = false
            }
            let box = Box()
            let t0 = monoWallNanos()
            let sem = DispatchSemaphore(value: 0)
            synth.write(utt) { buffer in
                if box.firstMs == nil {
                    box.firstMs = Double(monoWallNanos() - t0) / 1e6
                }
                if let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 {
                    box.buffers += 1
                } else {
                    box.done = true
                    sem.signal()
                }
            }
            // Wait up to 10 s for completion (off the async context).
            await Task.detached { _ = sem.wait(timeout: .now() + 10) }.value
            let rec: [String: Any] = [
                "type": "tts",
                "locale": locId,
                "voice_name": voice.name,
                "voice_quality_raw": quality,
                "first_buffer_ms": box.firstMs as Any,
                "buffers": box.buffers,
                "completed": box.done,
            ]
            emit(rec)
        }
        // Also list all pt-BR/en-US voices available.
        emit([
            "type": "tts_voices",
            "locale": locId,
            "count": voices.count,
            "voices": voices.map { "\($0.name) q=\($0.quality.rawValue)" },
        ])
    }
}

// MARK: - Auth check

func runAuthMode() async {
    let status = SFSpeechRecognizer.authorizationStatus()
    let name: String
    switch status {
    case .authorized: name = "authorized"
    case .denied: name = "denied"
    case .restricted: name = "restricted"
    case .notDetermined: name = "notDetermined"
    @unknown default: name = "unknown(\(status.rawValue))"
    }
    emit(["type": "auth", "sfspeechrecognizer_status": name])
}

// MARK: - main

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "probe"
let refPath = envPath("REF", default: FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("versailles-data/speech-spike/reference.json").path)
let outDir = envPath("OUT", default: "results")
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func envPath(_ key: String, default d: String) -> String {
    ProcessInfo.processInfo.environment[key] ?? d
}

switch mode {
case "probe":
    await runProbe()
case "stream":
    await runStreamMode(realtime: true, refPath: refPath, localeFilter: nil, outPath: "\(outDir)/stream-realtime.jsonl")
case "fast":
    await runStreamMode(realtime: false, refPath: refPath, localeFilter: nil, outPath: "\(outDir)/stream-fast.jsonl")
case "baseline":
    await runBaselineMode(refPath: refPath, outPath: "\(outDir)/baseline.jsonl")
case "tts":
    await runTTSMode()
case "auth":
    await runAuthMode()
default:
    log("unknown mode: \(mode) (probe|stream|fast|baseline|tts|auth)")
    exit(2)
}
