import Foundation

// Usage:
//   words-bench voices [--sentences <frases.tsv>] [--data <folder>]    makes the recordings
//   words-bench pieces [--sentences <frases.tsv>] [--model <folder>]   how the model's vocabulary spells each word
//   words-bench read [--every 1] [--out <file.tsv>]                    reads everything and writes each stretch that resembles a word
//   words-bench boost --bonus 2,4,6 [--blank]                          points for the listed words while decoding
//   words-bench check [--detail] [--rotate] [--once] [--texts <file>]  the app's own code, without and with the list
//                    [--without]                                     never gives the list, to compare the memory
//   words-bench hear [--asks <pedidos.tsv>] [--out <heard.tsv>]        requests as people say them, by the recognizer
//   words-bench route [--heard <heard.tsv>] [--detail]                 what the app does with each: at once, the model, ignored
//   words-bench cut <file.wav> --cut 5.2-6.4,…                         stretches of a real recording, by the app's own code
// Nothing is played and the microphone is not opened.

let arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func path(_ name: String, _ standard: String) -> URL {
    let at = arguments.firstIndex(of: name).map { $0 + 1 }
    let value = at.flatMap { $0 < arguments.count ? arguments[$0] : nil } ?? standard
    return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
}

@MainActor func option(_ name: String) -> String? {
    guard let at = arguments.firstIndex(of: name), at + 1 < arguments.count else { return nil }
    return arguments[at + 1]
}
let corpus = try Corpus(path("--sentences", "bench/WordsBench/frases.tsv"))
switch arguments.first {
case "voices": try await voices()
case "pieces": try pieces()
case "read": try await read()
case "boost": try await boost()
case "check": try await check()
case "cut": try await cut()
case "hear": try await hear()
case "route": try route()
default: print("voices, pieces, read, boost, check, cut, hear or route?")
}

@MainActor func voices() async throws {
    let data = path("--data", "~/versailles-data/words-bench/voices")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    // Base readings first (the plain speakers), so two jobs never make the same one.
    let plain = arguments.contains("--rotate") ? [] : readings().filter { ["luciana", "luciana-fast", "joana"].contains($0.0.name) }
    var jobs = (plain + readings()).map { (speaker: $0.0, text: $0.1.spoken) }[...]
    let count = jobs.count
    // Three at a time: this Mac is shared.
    let length = try await withThrowingTaskGroup(of: Int.self) { group in
        for _ in 0..<3 { if let job = jobs.popFirst() { group.addTask { try record(job.text, job.speaker, folder: data).count } } }
        var total = 0
        while let one = try await group.next() {
            total += one
            if let job = jobs.popFirst() { group.addTask { try record(job.text, job.speaker, folder: data).count } }
        }
        return total
    }
    let first = Set(try Speaker.all.map { try record(corpus.sentences[0].spoken, $0, folder: data) })
    print("\(count) recordings, \(length / 16_000) s; \(first.count) different of \(Speaker.all.count) speakers")
}

@MainActor func pieces() throws {
    let vocabulary = path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml").appendingPathComponent("parakeet_vocab.json")
    let tokenizer = try ParakeetTokenizer(url: vocabulary)
    let ids = tokenizer.idsByPiece()
    for word in corpus.words {
        let spelled = ParakeetTokenizer.spell(word, ids: ids)
        print("\(word): \(spelled?.compactMap { tokenizer.piece(for: $0) }.joined(separator: "|") ?? "not in the vocabulary")")
    }
}

struct Item { let voice: String; let sentence: Sentence; let encoded: Encoded }

/// Every speaker reads every sentence; with `--rotate`, each sentence has one speaker.
@MainActor func readings() -> [(Speaker, Sentence)] {
    if arguments.contains("--rotate") {
        return corpus.sentences.enumerated().map { (Speaker.all[$0.offset % Speaker.all.count], $0.element) }
    }
    return Speaker.all.flatMap { speaker in corpus.sentences.map { (speaker, $0) } }
}

/// Every recording through the encoder (kept on disk after the first time). `--every 3` takes one in three.
@MainActor func items(_ lab: Lab) async throws -> [Item] {
    let data = path("--data", "~/versailles-data/words-bench/voices"), frames = data.deletingLastPathComponent().appendingPathComponent("frames")
    try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
    let every = Int(option("--every") ?? "1") ?? 1
    var result: [Item] = [], index = 0
    for (speaker, sentence) in readings() {
        index += 1
        guard index % every == 0 else { continue }
        let cache = frames.appendingPathComponent(fileName(sentence.spoken, speaker) + ".f32")
        result.append(Item(voice: speaker.name, sentence: sentence, encoded: try await lab.encode(try record(sentence.spoken, speaker, folder: data), cache: cache)))
    }
    return result
}

/// Words of a reading: which pieces each one has.
func wordSpans(_ tokens: [ParakeetTimedToken], _ tokenizer: ParakeetTokenizer) -> [Range<Int>] {
    var spans: [Range<Int>] = []
    for index in tokens.indices {
        let piece = tokenizer.piece(for: tokens[index].id) ?? ""
        if spans.isEmpty || piece.hasPrefix(" ") || piece.hasPrefix("\u{2581}") { spans.append(index..<index + 1) } else {
            spans[spans.count - 1] = spans[spans.count - 1].lowerBound..<index + 1
        }
    }
    return spans
}

struct Listed { let text: String; let key: SoundKey; let spellings: [[Int]]; var pieces: [Int] { spellings[0] } }
@MainActor func listed(_ lab: Lab) -> [Listed] {
    // One at a time, so a word keeps its name whatever the list leaves out.
    corpus.words.compactMap { word in
        ParakeetWordList(PersonalWords([word]), tokenizer: lab.tokenizer).entries.first.map { Listed(text: word, key: $0.key, spellings: $0.spellings) }
    }
}

/// What the reading itself added up to over these pieces, until the frame `end`.
func walked(_ trace: Trace, _ span: Range<Int>, _ end: Int) -> Float {
    trace.steps.filter { span.contains($0.written) || $0.written == span.upperBound && $0.frame < end }.reduce(0) { $0 + $1.log }
}

/// Every stretch of one to three words that resembles a listed word, with both log-probabilities.
@MainActor func candidates(_ trace: Trace, _ encoded: Encoded, _ lab: Lab, _ words: [Listed], atLeast: Double) throws -> [(span: Range<Int>, heard: String, word: Listed, alike: Double, was: Float, would: Float)] {
    let spans = wordSpans(trace.tokens, lab.tokenizer)
    var result: [(span: Range<Int>, heard: String, word: Listed, alike: Double, was: Float, would: Float)] = []
    for first in spans.indices {
        for last in first..<min(spans.count, first + 3) {
            var span = spans[first].lowerBound..<spans[last].upperBound
            // A comma or a full stop after the word stays where it is.
            while span.count > 1, plainWords(lab.tokenizer.piece(for: trace.tokens[span.upperBound - 1].id) ?? "").isEmpty { span = span.lowerBound..<span.upperBound - 1 }
            let ids = trace.tokens[span].map(\.id), heard = lab.tokenizer.decode(ids), key = SoundKey(heard)
            guard key.sounds.count >= 2, !words.contains(where: { says($0.text, in: heard) }) else { continue }
            var was: Float?
            let begin = trace.steps.first { $0.written == span.lowerBound }?.frame ?? 0
            let end = span.upperBound < trace.tokens.count ? trace.tokens[span.upperBound].frame
                : min(encoded.count, trace.tokens[span.upperBound - 1].frame + 10)
            guard end > begin else { continue }
            for word in words {
                let alike = word.key.similarity(to: key)
                guard alike >= atLeast else { continue }
                if was == nil { was = walked(trace, span, end) }
                var would = -Float.infinity
                for pieces in word.spellings {
                    would = max(would, try lab.score(pieces, from: trace.before[span.lowerBound], in: encoded, frames: begin..<end, floor: max(would, (was ?? 0) - 14)))
                }
                result.append((span, heard, word, alike, was ?? 0, would))
            }
        }
    }
    return result
}

@MainActor func read() async throws {
    let lab = try await Lab(model: path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml"))
    let words = listed(lab), clock = ContinuousClock()
    let everything = try await items(lab)
    var lines: [String] = [], reading = Duration.zero, asking = Duration.zero
    for (index, item) in everything.enumerated() {
        let began = clock.now
        let trace = try lab.read(item.encoded)
        reading += clock.now - began
        let text = lab.tokenizer.decode(trace.tokens.map(\.id))
        lines.append("T\t\(index)\t\(item.voice)\t\(item.sentence.text)\t\(item.sentence.spoken)\t\(item.sentence.words.joined(separator: "|"))\t\(text)")
        let start = clock.now
        for c in try candidates(trace, item.encoded, lab, words, atLeast: Double(option("--alike") ?? "0.45") ?? 0.45) {
            let after = lab.tokenizer.decode(trace.tokens[..<c.span.lowerBound].map(\.id) + c.word.pieces + trace.tokens[c.span.upperBound...].map(\.id))
            lines.append("C\t\(index)\t\(c.span.lowerBound)-\(c.span.upperBound)\t\(c.heard)\t\(c.word.text)\t\(String(format: "%.3f\t%.2f\t%.2f", c.alike, c.was, c.would))\t\(after)")
        }
        asking += clock.now - start
    }
    let out = path("--out", "~/versailles-data/words-bench/read.tsv")
    try (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
    let one = clock.now
    for index in 0..<200 { _ = try lab.joint(everything[0].encoded, index % everything[0].encoded.count, lab.predictor(after: nil, 8192)) }
    print("one decoder and one joint call: \((clock.now - one) / 200)")
    print("\(everything.count) read; greedy \(reading / everything.count), scoring \(asking / everything.count) each; \(lab.jointCalls) joint and \(lab.predictorCalls) decoder calls")
}

/// Path a: points for every piece that begins or goes on with a listed word.
@MainActor func boost() async throws {
    let lab = try await Lab(model: path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml"))
    let words = listed(lab), everything = try await items(lab), overBlank = arguments.contains("--blank")
    let plain = try everything.map { lab.tokenizer.decode(try lab.read($0.encoded).tokens.map(\.id)) }
    for bonus in (option("--bonus") ?? "0").split(separator: ",").compactMap({ Float($0) }) {
        var said = 0, before = 0, found = 0, invented = 0, broken = 0, examples: [String] = []
        for (item, old) in zip(everything, plain) {
            let trace = try lab.read(item.encoded) { step, written in
                if step.token == 8192, !overBlank { return step.token }
                var wanted: Set<Int> = []
                for word in words {
                    wanted.insert(word.pieces[0])
                    for length in 1..<max(1, word.pieces.count) where written.suffix(length).elementsEqual(word.pieces[..<length]) {
                        wanted.insert(word.pieces[length])
                    }
                }
                var best = (id: step.token, score: step.log(of: step.token) + (wanted.contains(step.token) ? bonus : 0))
                for id in wanted where step.ids.contains(Int32(id)) && step.log(of: id) + bonus > best.score { best = (id, step.log(of: id) + bonus) }
                return best.id
            }
            let text = lab.tokenizer.decode(trace.tokens.map(\.id))
            for word in item.sentence.words {
                said += 1
                before += says(word, in: old) ? 1 : 0
                found += says(word, in: text) ? 1 : 0
            }
            let wrong = corpus.words.filter { says($0, in: text) && !item.sentence.words.contains($0) && !says($0, in: old) }
            invented += wrong.count
            if !wrong.isEmpty, examples.count < 6 { examples.append("\(item.sentence.text) -> \(text)") }
            if item.sentence.words.isEmpty, plainWords(text) != plainWords(old) { broken += 1 }
        }
        print("bonus \(bonus): \(before) -> \(found) of \(said) words; \(invented) invented; \(broken) sentences without them changed")
        examples.forEach { print("    \($0)") }
    }
}

@MainActor func cut() async throws {
    let inference = ParakeetCoreMLInference(directory: path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml"), idleTimeout: .seconds(600))
    let all = try samples(URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath)), list = PersonalWords(corpus.words)
    print("seconds | without the list | with it, when it changes something")
    for part in (option("--cut") ?? "").split(separator: ",") {
        let ends = part.split(separator: "-").compactMap { Double($0) }
        let audio = Array(all[Int(ends[0] * 16_000)..<min(all.count, Int(ends[1] * 16_000))])
        let plain = try await inference.read(audio).text, fixed = try await inference.read(audio, words: list).text
        print("\(part) | \(plain) | \(plain == fixed ? "" : fixed)")
    }
}

/// The app's code from end to end, on the same recordings: what the list changes, right or wrong, and what it costs.
@MainActor func check() async throws {
    let data = path("--data", "~/versailles-data/words-bench/voices"), clock = ContinuousClock()
    let inference = ParakeetCoreMLInference(directory: path("--model", "~/versailles-data/modelos-voz/parakeet-ultra-coreml"), idleTimeout: .seconds(600))
    try await inference.warmUp()
    let list = PersonalWords(corpus.words), every = Int(option("--every") ?? "1") ?? 1
    let silence = [Float](repeating: 0, count: 16_000), first = clock.now
    if !arguments.contains("--without") { _ = try await inference.read(silence, words: list) }
    print("first reading with the list: \(clock.now - first)")
    var perWord: [String: (said: Int, before: Int, after: Int)] = [:], wrong: [String] = [], texts: [String] = [], changed: [String] = []
    var extra: [Double] = [], count = 0, lost = 0, silent = 0
    for (index, (speaker, sentence)) in readings().enumerated() where index % every == 0 {
        let audio = try record(sentence.spoken, speaker, folder: data)
        // Each one twice, the shorter time of the two: the difference is a few milliseconds of a noisy measure.
        var plain = "", fixed = "", times = (Double.infinity, Double.infinity)
        for _ in 0..<(arguments.contains("--once") ? 1 : 2) {
            let start = clock.now
            plain = try await inference.read(audio).text
            let middle = clock.now
            fixed = arguments.contains("--without") ? plain : try await inference.read(audio, words: list).text
            times = (min(times.0, (middle - start) / .milliseconds(1)), min(times.1, (clock.now - middle) / .milliseconds(1)))
        }
        count += 1
        texts.append(plain)
        extra.append(times.1 - times.0)
        silent += sentence.words.isEmpty ? 1 : 0
        for word in sentence.words {
            let old = perWord[word] ?? (0, 0, 0), had = says(word, in: plain), has = says(word, in: fixed)
            perWord[word] = (old.said + 1, old.before + (had ? 1 : 0), old.after + (has ? 1 : 0))
            lost += had && !has ? 1 : 0
        }
        let invented = corpus.words.filter { says($0, in: fixed) && !says($0, in: plain) && !sentence.words.contains($0) }
        if !invented.isEmpty { wrong.append("\(speaker.name): \(sentence.spoken) | \(plain) | \(fixed)") }
        if plain != fixed { changed.append("\(speaker.name): \(sentence.spoken) | \(plain) | \(fixed)") }
    }
    for word in corpus.words { if let n = perWord[word] { print("\(pad(word, 12)) \(n.said) said, \(n.before) -> \(n.after)") } }
    let all = perWord.values.reduce((0, 0, 0)) { ($0.0 + $1.said, $0.1 + $1.before, $0.2 + $1.after) }
    print("\(count) recordings, \(silent) without any word: \(all.0) words said, \(all.1) -> \(all.2) right; \(changed.count) changed; \(wrong.count) with a word nobody said, \(lost) lost")
    wrong.forEach { print("  WRONG \($0)") }
    if let out = option("--texts") { try texts.joined(separator: "\n").write(to: URL(fileURLWithPath: out), atomically: true, encoding: .utf8) }
    if arguments.contains("--detail") { changed.forEach { print("  \($0)") } }
    extra.sort()
    func at(_ part: Double) -> String { String(format: "%.1f", extra[min(extra.count - 1, Int(part * Double(extra.count)))]) }
    print("the list of \(list.words.count) costs, ms: median \(at(0.5)), mean \(String(format: "%.1f", extra.reduce(0, +) / Double(extra.count))), 90% \(at(0.9)), 99% \(at(0.99)), most \(at(1)); \(100 * extra.filter { $0 > 10 }.count / extra.count)% over 10")
}

func pad(_ text: String, _ width: Int) -> String { text + String(repeating: " ", count: max(0, width - text.count)) }
