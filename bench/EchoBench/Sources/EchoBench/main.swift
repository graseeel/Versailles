import Foundation

// Usage:
//   echo-bench [--text] [--detail] [--data <folder>] [--model <folder>] [--lead 1.5,6] [--ratio -5,0,5,10]
//   echo-bench real <folder with mic.wav and ref.wav> [--model <folder>] [--out <file.wav>] [--cut auto | --cut 12.5-15,20-22] [--music 1-5] [--start 29] [--headphones]
// Nothing is played and the microphone is not opened.

let phrases = ["Versailles.", "Coloca em tela cheia.", "Pausa a música.", "Aumenta o volume.", "Pula dez segundos.",
               "Próxima música.", "Volta para as notas."]
let lyrics = "Eu vim de longe pra te ver dançar, a noite inteira sem parar. Leva meu coração contigo, meu amor, "
    + "que a cidade acorda devagar e o sol já vem."

let arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let at = arguments.firstIndex(of: name), at + 1 < arguments.count else { return nil }
    return arguments[at + 1]
}
@MainActor func numbers(_ name: String, _ standard: [Double]) -> [Double] {
    option(name)?.split(separator: ",").compactMap { Double($0) } ?? standard
}
@MainActor func folder(_ name: String, _ standard: String) -> URL {
    URL(fileURLWithPath: ((option(name) ?? standard) as NSString).expandingTildeInPath)
}
/// "1.5-3,7-8" in samples.
func spans(_ text: String) -> [Range<Int>] {
    text.split(separator: ",").compactMap { part in
        let ends = part.split(separator: "-").compactMap { Double($0) }
        return ends.count == 2 && ends[0] < ends[1] ? Int(ends[0] * 16_000)..<Int(ends[1] * 16_000) : nil
    }
}
func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

let model = folder("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml")
if arguments.first == "real" {
    try await real()
} else {
    try await simulated()
}

@MainActor func simulated() async throws {
    let data = folder("--data", "~/versailles-data/eco-bench")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let withText = arguments.contains("--text"), detail = arguments.contains("--detail")
    let recognizer = withText ? Recognizer(model: model) : nil
    let singer = try spoken(lyrics, voice: "Rocko (Português (Brasil))", folder: data)
    let voices = ["Luciana", "Eddy (Português (Brasil))"]
    print("lead ratio | dB before / during | false voice / found | learned s | exact sentences and word errors without / with / clean")
    for lead in numbers("--lead", [1.5, 6]) {
        for ratio in numbers("--ratio", [-5, 0, 5, 10]) {
            // The scenes three at a time; the recognizer and the timing after, one by one.
            var jobs: [(phrase: String, voice: [Float], seed: UInt64)] = []
            for (v, voice) in voices.enumerated() {
                for (p, phrase) in phrases.enumerated() {
                    jobs.append((phrase, try spoken(phrase, voice: voice, folder: data), UInt64(10 * p + v + 1)))
                }
            }
            let scenes = await inThrees(jobs) {
                Scene(phrase: $0.voice, singer: singer, ratio: Float(ratio), lead: lead, seed: $0.seed)
            }
            var total = Totals()
            for (job, scene) in zip(jobs, scenes) {
                let result = cancel(EchoCanceller(), microphone: scene.microphone, left: scene.left, right: scene.right)
                let m = Measures(scene: scene, result: result)
                total.add(m, cost: result.secondsPerBlock)
                var line = String(format: "%5.1f %5.1f  %.2f %.2f  %@", m.before, m.during, m.falseVoice, m.foundVoice,
                                  m.learned.map { String(format: "%.2f", $0) } ?? "-")
                line = "  \(pad(job.phrase, 24)) \(line)"
                if let recognizer {
                    let cut = max(0, scene.speech.lowerBound - 4_800)..<min(scene.microphone.count, scene.speech.upperBound + 8_000)
                    let without = try await recognizer.text(scene.microphone[cut])
                    let with = try await recognizer.text(result.output[cut])
                    let clean = try await recognizer.text(scene.voice[cut])
                    total.add(said: job.phrase, without: without, with: with, clean: clean)
                    line += "  | \(without) | \(with) | \(clean)"
                }
                if detail { print(line) }
            }
            print(String(format: "%4.1f %5.0f | ", lead, ratio) + total.summary)
        }
    }
}

/// `mic.wav` and `ref.wav` on one timeline: levels second by second and, with `--cut`, the text of each stretch.
@MainActor func real() async throws {
    guard arguments.count > 1 else { print("which folder?"); return }
    let source = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath)
    // `--start`: the canceller wakes up knowing nothing at this second; the times printed are still the file's.
    let start = Int((numbers("--start", [0]).first ?? 0) * 16_000)
    let microphone = Array(try readAudio(source.appendingPathComponent("mic.wav"))[0][start...])
    let reference = try readAudio(source.appendingPathComponent("ref.wav")).map { channel in
        // `--headphones`: a reference from another moment, as if the music did not reach the microphone.
        arguments.contains("--headphones") ? Array((channel[320_000...] + channel[..<320_000]).dropFirst(start))
            : Array(channel[start...])
    }
    let result = cancel(EchoCanceller(), microphone: microphone, left: reference[0], right: reference[reference.count - 1])
    print("second | microphone | left | taken dB | estimated echo | person speaking")
    for second in 0..<(result.reports.count * 256 / 16_000) {
        let range = second * 16_000..<(second + 1) * 16_000
        let reports = result.reports[(range.lowerBound / 256)..<min(result.reports.count, range.upperBound / 256)]
        let a = rms(microphone[range]), b = rms(result.output[range])
        let echo = reports.reduce(0) { $0 + $1.echo } / Float(reports.count)
        print(String(format: "%4d | %.4f | %.4f | %5.1f | %.4f | %.2f", second + start / 16_000, a, b, decibels(a, over: b), echo,
                     Float(reports.count { $0.personSpeaking }) / Float(reports.count)))
    }
    judgeVoice(output: highPassed(result.output), reports: result.reports)
    print(String(format: "%.0f us per block", result.secondsPerBlock * 1e6))
    // Stretches with only music: how much came out of each one.
    if let music = option("--music") {
        // Only where voices live: below 300 Hz the microphone's own rumble is louder than the music.
        let before = highPassed(microphone), after = highPassed(result.output)
        var line = "", sum: Float = 0, count: Float = 0
        for stretch in spans(music) {
            let range = max(0, stretch.lowerBound - start)..<min(stretch.upperBound - start, result.reports.count * 256)
            let taken = decibels(rms(before[range]), over: rms(after[range]))
            line += String(format: " %.1f", taken)
            sum += taken
            count += 1
        }
        print("music only, dB above 300 Hz:\(line) | mean \(String(format: "%.1f", sum / max(1, count)))")
    }
    if let out = option("--out") { try writeAudio(result.output, to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath)) }
    guard let cuts = option("--cut") else { return }
    let stretches = cuts == "auto" ? voices(in: result.reports)
        : spans(cuts).map { max(0, $0.lowerBound - start)..<min(microphone.count, $0.upperBound - start) }
    let recognizer = Recognizer(model: model)
    print("seconds | heard without | heard with")
    for range in stretches where !range.isEmpty {
        let times = String(format: "%.1f-%.1f", Double(range.lowerBound + start) / 16_000, Double(range.upperBound + start) / 16_000)
        print("\(times) | \(try await recognizer.text(microphone[range])) | \(try await recognizer.text(result.output[range]))")
    }
}

/// Where `personSpeaking` says there is a voice, with 0.4 s before and joined over pauses of up to 0.5 s.
func voices(in reports: [EchoCanceller.Report]) -> [Range<Int>] {
    var found: [Range<Int>] = []
    for (index, report) in reports.enumerated() where report.personSpeaking {
        let block = max(0, index * 256 - 6_400)..<min(reports.count * 256, (index + 1) * 256 + 1_600)
        if let last = found.last, block.lowerBound <= last.upperBound {
            found[found.count - 1] = last.lowerBound..<block.upperBound
        } else {
            found.append(block)
        }
    }
    return found
}

/// `personSpeaking` against the level of what was left, which in this recording tells voice from music: after 5 s
/// a block above 0.012 is a voice and one below 0.004, with no voice in the last half second, is not.
func judgeVoice(output: [Float], reports: [EchoCanceller.Report]) {
    var voice = 0, found = 0, music = 0, wrong = 0, quiet = 100, waits: [Int] = [], onset: Int?
    for index in 312..<reports.count {
        let level = rms(output[index * 256..<(index + 1) * 256])
        if level > 0.012 {
            voice += 1
            found += reports[index].personSpeaking ? 1 : 0
            if quiet > 30 { onset = index }
            quiet = 0
        } else {
            quiet += 1
            if quiet > 30, level < 0.004 {
                music += 1
                wrong += reports[index].personSpeaking ? 1 : 0
            }
        }
        if let began = onset, reports[index].personSpeaking {
            waits.append(index - began)
            onset = nil
        }
    }
    waits.sort()
    let middle = waits.isEmpty ? 0 : waits[waits.count / 2] * 16, last = (waits.last ?? 0) * 16
    print("voice found in \(found) of \(voice) loud blocks, wrong in \(wrong) of \(music) blocks of music; "
        + "\(waits.count) starts, noticed after \(middle) ms (median), \(last) ms (worst)")
}
